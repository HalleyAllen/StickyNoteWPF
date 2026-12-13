using Microsoft.AspNetCore.Antiforgery;
using Microsoft.AspNetCore.Identity;
using StickyNoteWPF.Sync;

namespace StickyNote.Sync.Server;

public static class AccountWeb
{
    private const string CookieName = "StickyNote.WebSession";
    public static void MapAccountWeb(this WebApplication app)
    {
        var secure = app.Configuration.GetValue("Sync:WebCookieSecure", true);
        app.UseCookiePolicy(new CookiePolicyOptions
        {
            Secure = secure ? CookieSecurePolicy.Always : CookieSecurePolicy.SameAsRequest
        });
        CookieOptions Cookie() => new() { HttpOnly = true, Secure = secure, SameSite = SameSiteMode.Strict, Path = "/", MaxAge = TimeSpan.FromHours(8), IsEssential = true };
        var hasher = app.Services.GetRequiredService<IPasswordHasher<string>>();
        var dummy = hasher.HashPassword("dummy", Guid.NewGuid().ToString());
        app.Use(async (ctx, next) =>
        {
            if (ctx.Request.Path.StartsWithSegments("/web"))
            {
                ctx.Response.Headers.CacheControl = "no-store";
                if (!HttpMethods.IsGet(ctx.Request.Method))
                {
                    try { await ctx.RequestServices.GetRequiredService<IAntiforgery>().ValidateRequestAsync(ctx); }
                    catch (AntiforgeryValidationException) { ctx.Response.StatusCode = 400; await ctx.Response.WriteAsJsonAsync(new ApiError("页面校验已失效，请刷新页面后重试。")); return; }
                }
                if (ctx.Request.Path != "/web/csrf" && ctx.Request.Path != "/web/login")
                {
                    var db = ctx.RequestServices.GetRequiredService<SyncDatabase>();
                    var token = ctx.Request.Cookies[CookieName] ?? "";
                    var id = db.Authenticate(token, "web");
                    var user = id is null ? null : db.UserById(id);
                    if (user is null || user.Disabled) { ctx.Response.StatusCode = 401; await ctx.Response.WriteAsJsonAsync(new ApiError("登录已失效，请重新登录。")); return; }
                    if (ctx.Request.Path.StartsWithSegments("/web/admin") && !user.IsAdmin) { ctx.Response.StatusCode = 403; await ctx.Response.WriteAsJsonAsync(new ApiError("需要管理员权限。")); return; }
                    ctx.Items["WebUser"] = user; ctx.Items["WebToken"] = token;
                }
            }
            await next();
        });
        app.Use(async (ctx, next) =>
        {
            ctx.Response.Headers["X-Content-Type-Options"] = "nosniff";
            ctx.Response.Headers["Referrer-Policy"] = "no-referrer";
            ctx.Response.Headers["Content-Security-Policy"] = "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'";
            await next();
        });
        app.UseStaticFiles();
        app.MapGet("/", () => Results.Redirect("/account.html"));
        app.MapGet("/web/csrf", (HttpContext c, IAntiforgery a) => Results.Ok(new { token = a.GetAndStoreTokens(c).RequestToken }));
        app.MapPost("/web/login", (Credentials input, HttpContext c, SyncDatabase db) =>
        {
            if (!Valid(input.Username, input.Password)) return Error("用户名或密码错误。", 401);
            var user = db.FindUser(input.Username);
            var result = hasher.VerifyHashedPassword(input.Username, user?.PasswordHash ?? dummy, input.Password);
            var session = user is { Disabled: false } && result != PasswordVerificationResult.Failed ? db.CreateSession(user, "web") : null;
            if (session is null) return Error("用户名或密码错误。", 401);
            c.Response.Cookies.Append(CookieName, session.Token, Cookie()); return Results.Ok(new { username = user!.Username });
        }).RequireRateLimiting("web-auth");
        app.MapPost("/web/logout", (HttpContext c, SyncDatabase db) => { db.Revoke(Token(c)); c.Response.Cookies.Delete(CookieName, Cookie()); return Results.NoContent(); });
        app.MapGet("/web/me", (HttpContext c, SyncDatabase db) => Results.Ok(db.Accounts(id: User(c).Id).Single()));
        app.MapGet("/web/sessions", (HttpContext c, SyncDatabase db) => Results.Ok(db.Sessions(User(c).Id, Token(c))));
        app.MapPost("/web/sessions/revoke", (SessionAction input, HttpContext c, SyncDatabase db) => { db.RevokeSession(User(c).Id, input.SessionId); return Results.NoContent(); });
        app.MapPost("/web/sessions/revoke-others", (HttpContext c, SyncDatabase db) => { db.RevokeOthers(User(c).Id, Token(c)); return Results.NoContent(); });
        app.MapPost("/web/password", (PasswordChange input, HttpContext c, SyncDatabase db) =>
        {
            var u = User(c);
            if (!Valid(u.Username, input.NewPassword) || input.OldPassword is not { Length: >= 10 and <= 128 }) return Error("密码需为 10–128 位。");
            if (hasher.VerifyHashedPassword(u.Username, u.PasswordHash, input.OldPassword) == PasswordVerificationResult.Failed) return Error("当前密码错误。");
            if (!db.ChangePassword(u.Id, hasher.HashPassword(u.Username, input.NewPassword), u.PasswordHash)) return Error("账号状态已改变，请重新登录。", 409);
            c.Response.Cookies.Delete(CookieName, Cookie()); return Results.NoContent();
        }).RequireRateLimiting("web-auth");
        app.MapGet("/web/admin/users", (string? q, SyncDatabase db) => Results.Ok(db.Accounts((q ?? "")[..Math.Min(q?.Length ?? 0, 40)])));
        app.MapGet("/web/admin/users/{id}/sessions", (string id, HttpContext c, SyncDatabase db) => Results.Ok(db.Sessions(id, Token(c))));
        app.MapPost("/web/admin/users/{id}/sessions/revoke", (string id, SessionAction input, SyncDatabase db) => { db.RevokeSession(id, input.SessionId); return Results.NoContent(); });
        app.MapPost("/web/admin/users/{id}/disabled", (string id, DisableAction input, SyncDatabase db) => db.SetDisabled(id, input.Disabled) ? Results.NoContent() : Error("账号不存在，或此账号是受保护的管理员。", 409));
        app.MapPost("/web/admin/users/{id}/password", (string id, ResetPassword input, SyncDatabase db) =>
        {
            var u = db.UserById(id); if (u is null) return Error("账号不存在。", 404);
            if (!Valid(u.Username, input.NewPassword)) return Error("密码需为 10–128 位。");
            return db.ChangePassword(id, hasher.HashPassword(u.Username, input.NewPassword)) ? Results.NoContent() : Error("请先启用账号。", 409);
        }).RequireRateLimiting("web-auth");
        app.MapPost("/web/admin/users/{id}/delete", (string id, DeleteAction input, SyncDatabase db) => db.DeleteUser(id, input.Confirmation) ? Results.NoContent() : Error("确认用户名不匹配，或此账号是受保护的管理员。", 409));
    }
    public static bool Valid(string? username, string? password) => username is not null && password is { Length: >= 10 and <= 128 } && System.Text.RegularExpressions.Regex.IsMatch(username, "\\A[a-zA-Z0-9_-]{3,40}\\z");
    private static IResult Error(string message, int status = 400) => Results.Json(new ApiError(message), statusCode: status);
    private static SyncDatabase.User User(HttpContext c) => (SyncDatabase.User)c.Items["WebUser"]!;
    private static string Token(HttpContext c) => (string)c.Items["WebToken"]!;
    public record PasswordChange(string OldPassword, string NewPassword);
    public record ResetPassword(string NewPassword);
    public record SessionAction(string SessionId);
    public record DisableAction(bool Disabled);
    public record DeleteAction(string Confirmation);
}
