using System.Diagnostics;
using System.Net;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Text.Json;
using Microsoft.Data.Sqlite;

internal static class WebAdminTests
{
    public static async Task RunAsync(Action<bool,string> check,string serverDll,string root)
    {
        var data=Path.Combine(root,"Tests","TestResults",Guid.NewGuid().ToString("N")); Directory.CreateDirectory(data);
        var legacyToken = new string('A', 64);
        // 真实旧版结构：迁移必须保留账号、token 和快照。
        using(var db=new SqliteConnection($"Data Source={Path.Combine(data,"sync.db")}")){
            db.Open(); using var cmd=db.CreateCommand(); cmd.CommandText="""
                CREATE TABLE Users(Id TEXT PRIMARY KEY,Username TEXT NOT NULL,NormalizedName TEXT NOT NULL UNIQUE,PasswordHash TEXT NOT NULL);
                CREATE TABLE Sessions(TokenHash TEXT PRIMARY KEY,UserId TEXT NOT NULL REFERENCES Users(Id) ON DELETE CASCADE,ExpiresAt INTEGER NOT NULL);
                CREATE TABLE Snapshots(UserId TEXT PRIMARY KEY REFERENCES Users(Id) ON DELETE CASCADE,Revision INTEGER NOT NULL DEFAULT 0,Payload TEXT NOT NULL);
                INSERT INTO Users VALUES('legacy','legacy','LEGACY','unused');
                INSERT INTO Snapshots VALUES('legacy',7,'{"notes":[],"taskLists":[]}');
                """;cmd.ExecuteNonQuery();
            cmd.CommandText="INSERT INTO Sessions VALUES($hash,'legacy',$expires)";
            cmd.Parameters.AddWithValue("$hash",Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(legacyToken))));
            cmd.Parameters.AddWithValue("$expires",DateTimeOffset.UtcNow.AddDays(1).ToUnixTimeSeconds());
            cmd.ExecuteNonQuery();
        }
        var key=Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
        var l=new TcpListener(IPAddress.Loopback,0);l.Start();var url=$"http://127.0.0.1:{((IPEndPoint)l.LocalEndpoint).Port}/";l.Stop();
        Process Launch(bool init=false, bool secure=false){var i=new ProcessStartInfo("dotnet"){WorkingDirectory=Path.Combine(root,"Server"),UseShellExecute=false,CreateNoWindow=true,RedirectStandardOutput=true,RedirectStandardError=true};i.ArgumentList.Add(serverDll);if(init)i.ArgumentList.Add("--initialize-admin");i.Environment["Sync__ServerKey"]=key;i.Environment["Sync__DataDirectory"]=data;i.Environment["Sync__AdminUsername"]="operator";i.Environment["Sync__AdminPassword"]="admin-password-123";i.Environment["Sync__WebCookieSecure"]=secure.ToString();i.Environment["ASPNETCORE_URLS"]=url;i.Environment["Logging__LogLevel__Default"]="Error";var p=Process.Start(i)!;p.BeginOutputReadLine();p.BeginErrorReadLine();return p;}
        using(var p=Launch(true)){await p.WaitForExitAsync();check(p.ExitCode==0,"首次命令初始化管理员并迁移旧数据库");}
        using(var p=Launch(true)){await p.WaitForExitAsync();check(p.ExitCode!=0,"重复初始化拒绝覆盖管理员");}
        using var process=Launch();
        using var anonymous=new HttpClient{BaseAddress=new(url)};
        var adminCookies = new CookieContainer();
        using var admin=new HttpClient(new HttpClientHandler{CookieContainer=adminCookies}){BaseAddress=new(url)};
        using var user=new HttpClient(new HttpClientHandler{CookieContainer=new()}){BaseAddress=new(url)};
        async Task<JsonElement> Json(HttpResponseMessage r){r.EnsureSuccessStatusCode();return await r.Content.ReadFromJsonAsync<JsonElement>();}
        async Task<string> Csrf(HttpClient c)=>(await Json(await c.GetAsync("web/csrf"))).GetProperty("token").GetString()!;
        async Task<HttpResponseMessage> Post(HttpClient c,string path,object body,string? csrf){var req=new HttpRequestMessage(HttpMethod.Post,path){Content=JsonContent.Create(body)};if(csrf!=null)req.Headers.Add("X-CSRF-Token",csrf);return await c.SendAsync(req);}
        async Task<HttpResponseMessage> Client(string path,object? body=null,string? token=null){var r=new HttpRequestMessage(body==null?HttpMethod.Get:HttpMethod.Post,path);r.Headers.Add("X-Server-Key",key);if(token!=null)r.Headers.Authorization=new("Bearer",token);if(body!=null)r.Content=JsonContent.Create(body);return await anonymous.SendAsync(r);}
        try{
            for(int i=0;i<100;i++){try{if((await anonymous.GetAsync("health")).IsSuccessStatusCode)break;}catch(HttpRequestException){}await Task.Delay(100);}
            check((await anonymous.GetAsync("account.html")).IsSuccessStatusCode,"网页入口可用");
            check((await Client("api/sync",token:legacyToken)).IsSuccessStatusCode,"旧客户端 token 迁移后仍有效");
            check((await Client("web/admin/users")).StatusCode==HttpStatusCode.Unauthorized,"共享连接密钥不能授权管理接口");
            check((await Post(admin,"web/login",new{username="operator",password="admin-password-123"},null)).StatusCode==HttpStatusCode.BadRequest,"登录同样要求防伪请求校验");
            var ac=await Csrf(admin);await Json(await Post(admin,"web/login",new{username="operator",password="admin-password-123"},ac));
            var webToken = adminCookies.GetCookies(new Uri(url))["StickyNote.WebSession"]!.Value;
            check((await Client("api/sync",token:webToken)).StatusCode==HttpStatusCode.Unauthorized,"网页会话不能作为客户端 Bearer token");
            check((await Post(admin,"web/logout",new{},"forged-token")).StatusCode==HttpStatusCode.BadRequest,"伪造防伪令牌不能退出会话");
            var rows=await Json(await admin.GetAsync("web/admin/users?q=legacy"));check(rows.GetArrayLength()==1&&rows[0].GetProperty("revision").GetInt64()==7&&rows[0].GetProperty("updatedAt").ValueKind==JsonValueKind.Null,"旧快照保留版本且不虚构更新时间");
            var account=await Json(await Client("api/auth/register",new{username="webuser",password="user-password-123"}));var id=account.GetProperty("userId").GetString()!;var token=account.GetProperty("token").GetString()!;
            user.DefaultRequestHeaders.Authorization=new("Bearer",token);check((await user.GetAsync("web/me")).StatusCode==HttpStatusCode.Unauthorized,"客户端 token 不能充当网页会话");user.DefaultRequestHeaders.Authorization=null;
            var uc=await Csrf(user);await Json(await Post(user,"web/login",new{username="webuser",password="user-password-123"},uc));
            check((await user.GetAsync("web/admin/users")).StatusCode==HttpStatusCode.Forbidden,"普通账号不能列出服务器账号");
            check((await Post(user,$"web/admin/users/{id}/disabled",new{disabled=true},uc)).StatusCode==HttpStatusCode.Forbidden,"普通账号不能调用管理操作");
            check((await Post(admin,$"web/admin/users/{id}/disabled",new{disabled=true},null)).StatusCode==HttpStatusCode.BadRequest,"管理操作拒绝缺失防伪令牌");
            var ss=await Json(await user.GetAsync("web/sessions"));var sid=ss.EnumerateArray().Single(x=>x.GetProperty("kind").GetString()=="client").GetProperty("id").GetString();
            var adminSession = (await Json(await admin.GetAsync("web/sessions")))[0].GetProperty("id").GetString();
            await Post(user,"web/sessions/revoke",new{sessionId=adminSession},uc);
            check((await admin.GetAsync("web/me")).IsSuccessStatusCode,"普通用户无法撤销其他账号的会话");
            check((await Post(user,"web/sessions/revoke",new{sessionId=sid},uc)).IsSuccessStatusCode,"普通用户可撤销自己的客户端会话");
            check((await Client("api/sync",token:token)).StatusCode==HttpStatusCode.Unauthorized,"撤销后客户端立即失效");
            var login=await Json(await Client("api/auth/login",new{username="webuser",password="user-password-123"}));token=login.GetProperty("token").GetString()!;
            check((await Post(admin,$"web/admin/users/{id}/disabled",new{disabled=true},ac)).IsSuccessStatusCode,"管理员禁用账号");
            check((await user.GetAsync("web/me")).StatusCode==HttpStatusCode.Unauthorized&&(await Client("api/sync",token:token)).StatusCode==HttpStatusCode.Unauthorized,"禁用同时撤销网页和客户端会话");
            check((await Client("api/auth/login",new{username="webuser",password="user-password-123"})).StatusCode==HttpStatusCode.Unauthorized,"禁用账号不能重新登录");
            await Post(admin,$"web/admin/users/{id}/disabled",new{disabled=false},ac);
            check((await Client("api/sync",token:token)).StatusCode==HttpStatusCode.Unauthorized,"启用不会复活旧 token");
            await Json(await Post(user,"web/login",new{username="webuser",password="user-password-123"},uc));
            check((await Post(admin,$"web/admin/users/{id}/password",new{newPassword="reset-password-456"},ac)).IsSuccessStatusCode,"管理员重置密码");
            check((await user.GetAsync("web/me")).StatusCode==HttpStatusCode.Unauthorized,"重置密码撤销网页会话");
            check((await Client("api/auth/login",new{username="webuser",password="user-password-123"})).StatusCode==HttpStatusCode.Unauthorized,"旧密码不能再登录");
            await Json(await Post(user,"web/login",new{username="webuser",password="reset-password-456"},uc));
            check((await Post(user,"web/password",new{oldPassword="wrong-password",newPassword="changed-password-789"},uc)).StatusCode==HttpStatusCode.BadRequest,"自助改密校验旧密码");
            check((await Post(user,"web/password",new{oldPassword="reset-password-456",newPassword="changed-password-789"},uc)).IsSuccessStatusCode,"普通用户自助修改密码");
            check((await user.GetAsync("web/me")).StatusCode==HttpStatusCode.Unauthorized,"自助改密撤销当前网页会话");
            await Json(await Post(user,"web/login",new{username="webuser",password="changed-password-789"},uc));
            var other = await Json(await Client("api/auth/login",new{username="webuser",password="changed-password-789"}));
            await Post(user,"web/sessions/revoke-others",new{},uc);
            check((await user.GetAsync("web/me")).IsSuccessStatusCode && (await Client("api/sync",token:other.GetProperty("token").GetString())).StatusCode==HttpStatusCode.Unauthorized,"撤销其他会话保留当前会话");
            var aid=(await Json(await admin.GetAsync("web/me"))).GetProperty("id").GetString();
            check((await Post(admin,$"web/admin/users/{aid}/delete",new{confirmation="operator"},ac)).StatusCode==HttpStatusCode.Conflict,"禁止删除管理员");
            check((await Post(admin,$"web/admin/users/{aid}/disabled",new{disabled=true},ac)).StatusCode==HttpStatusCode.Conflict,"禁止禁用管理员");
            check((await Post(admin,$"web/admin/users/{id}/delete",new{confirmation="wrong"},ac)).StatusCode==HttpStatusCode.Conflict,"删除必须精确确认用户名");
            check((await Post(admin,$"web/admin/users/{id}/delete",new{confirmation="webuser"},ac)).IsSuccessStatusCode,"确认后删除账号");
            using(var db=new SqliteConnection($"Data Source={Path.Combine(data,"sync.db")}")){db.Open();using var cmd=db.CreateCommand();cmd.CommandText="SELECT (SELECT count(*) FROM Users WHERE Id=$id)+(SELECT count(*) FROM Sessions WHERE UserId=$id)+(SELECT count(*) FROM Snapshots WHERE UserId=$id)";cmd.Parameters.AddWithValue("$id",id);check((long)cmd.ExecuteScalar()! == 0,"删除级联清除账号、会话和同步快照");}
            await Post(admin,"web/logout",new{},ac);check((await admin.GetAsync("web/me")).StatusCode==HttpStatusCode.Unauthorized,"网页退出撤销当前会话");
        }finally{if(!process.HasExited){process.Kill(true);await process.WaitForExitAsync();}}
        using var production = Launch(secure:true);
        using var proxy = new HttpClient(new HttpClientHandler { UseCookies=false }) { BaseAddress=new(url) };
        try
        {
            for(int i=0;i<100;i++){try{if((await proxy.GetAsync("health")).IsSuccessStatusCode)break;}catch(HttpRequestException){}await Task.Delay(100);}
            // 模拟 HTTPS 入口转发到 HTTP 后端；浏览器的 Secure Cookie 由代理传入。
            using var csrfResponse = await proxy.GetAsync("web/csrf");
            var productionCsrf = (await Json(csrfResponse)).GetProperty("token").GetString();
            var cookie = csrfResponse.Headers.GetValues("Set-Cookie").Single();
            check(cookie.Contains("secure",StringComparison.OrdinalIgnoreCase) && cookie.Contains("httponly",StringComparison.OrdinalIgnoreCase),"HTTPS 代理内部 HTTP 连接可生成 Secure 防伪 Cookie");
            proxy.DefaultRequestHeaders.Add("Cookie",cookie.Split(';')[0]);
            using var login = await Post(proxy,"web/login",new{username="operator",password="admin-password-123"},productionCsrf);
            check(login.IsSuccessStatusCode && login.Headers.GetValues("Set-Cookie").Single().Contains("secure",StringComparison.OrdinalIgnoreCase),"生产配置经 HTTP 后端登录成功且会话 Cookie 保持 Secure");
        }
        finally { if(!production.HasExited){production.Kill(true);await production.WaitForExitAsync();} }
    }
}
