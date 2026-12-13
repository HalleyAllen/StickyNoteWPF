using System.Security.Cryptography;
using Microsoft.Data.Sqlite;
using StickyNoteWPF.Sync;

namespace StickyNote.Sync.Server;

public sealed class SyncDatabase
{
    private readonly string _connectionString;
    public string DataDirectory { get; }
    public SyncDatabase(IConfiguration configuration, IWebHostEnvironment environment)
    {
        DataDirectory = Path.GetFullPath(configuration["Sync:DataDirectory"] ?? "data", environment.ContentRootPath);
        Directory.CreateDirectory(DataDirectory);
        _connectionString = new SqliteConnectionStringBuilder { DataSource = Path.Combine(DataDirectory, "sync.db"), ForeignKeys = true, Mode = SqliteOpenMode.ReadWriteCreate, DefaultTimeout = 15 }.ToString();
        using var db = Open();
        Execute(db, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS Users (Id TEXT PRIMARY KEY, Username TEXT NOT NULL, NormalizedName TEXT NOT NULL UNIQUE, PasswordHash TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS Sessions (TokenHash TEXT PRIMARY KEY, UserId TEXT NOT NULL REFERENCES Users(Id) ON DELETE CASCADE, ExpiresAt INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS Snapshots (UserId TEXT PRIMARY KEY REFERENCES Users(Id) ON DELETE CASCADE, Revision INTEGER NOT NULL DEFAULT 0, Payload TEXT NOT NULL);
            """);
        using var tx = db.BeginTransaction();
        AddColumn(db, "Users", "IsAdmin", "INTEGER NOT NULL DEFAULT 0");
        AddColumn(db, "Users", "Disabled", "INTEGER NOT NULL DEFAULT 0");
        AddColumn(db, "Sessions", "Kind", "TEXT NOT NULL DEFAULT 'client'");
        AddColumn(db, "Sessions", "Id", "TEXT");
        AddColumn(db, "Sessions", "CreatedAt", "INTEGER");
        AddColumn(db, "Snapshots", "UpdatedAt", "INTEGER");
        Execute(db, "UPDATE Sessions SET Id=lower(hex(randomblob(16))) WHERE Id IS NULL; CREATE UNIQUE INDEX IF NOT EXISTS SessionId ON Sessions(Id); CREATE INDEX IF NOT EXISTS SessionUser ON Sessions(UserId);");
        tx.Commit();
    }
    private static void AddColumn(SqliteConnection db, string table, string column, string type)
    {
        using var cmd = db.CreateCommand(); cmd.CommandText = $"PRAGMA table_info({table})";
        using var r = cmd.ExecuteReader(); var found = false;
        while (r.Read()) if (r.GetString(1) == column) found = true;
        r.Close(); if (!found) Execute(db, $"ALTER TABLE {table} ADD COLUMN {column} {type}");
    }
    private SqliteConnection Open() { var db = new SqliteConnection(_connectionString); db.Open(); return db; }
    private static SqliteCommand Command(SqliteConnection db, string sql, params (string, object?)[] values)
    {
        var cmd = db.CreateCommand(); cmd.CommandText = sql;
        foreach (var (key, value) in values) cmd.Parameters.AddWithValue(key, value ?? DBNull.Value);
        return cmd;
    }
    private static int Execute(SqliteConnection db, string sql, params (string, object?)[] values) { using var cmd = Command(db, sql, values); return cmd.ExecuteNonQuery(); }
    public record User(string Id, string Username, string PasswordHash, bool IsAdmin = false, bool Disabled = false);
    private static User GetUser(SqliteDataReader r) => new(r.GetString(0), r.GetString(1), r.GetString(2), r.GetBoolean(3), r.GetBoolean(4));
    public User? FindUser(string username) { using var db = Open(); using var cmd = Command(db, "SELECT Id,Username,PasswordHash,IsAdmin,Disabled FROM Users WHERE NormalizedName=$name", ("$name", username.ToUpperInvariant())); using var r = cmd.ExecuteReader(); return r.Read() ? GetUser(r) : null; }
    public User? UserById(string id) { using var db = Open(); using var cmd = Command(db, "SELECT Id,Username,PasswordHash,IsAdmin,Disabled FROM Users WHERE Id=$id", ("$id", id)); using var r = cmd.ExecuteReader(); return r.Read() ? GetUser(r) : null; }
    public bool CreateUser(User user, bool bootstrap = false)
    {
        using var db = Open(); using var tx = db.BeginTransaction();
        if (bootstrap) { using var c = Command(db, "SELECT COUNT(*) FROM Users WHERE IsAdmin=1"); if ((long)c.ExecuteScalar()! > 0) return false; }
        try
        {
            Execute(db, "INSERT INTO Users(Id,Username,NormalizedName,PasswordHash,IsAdmin) VALUES($id,$name,$normalized,$hash,$admin)", ("$id", user.Id), ("$name", user.Username), ("$normalized", user.Username.ToUpperInvariant()), ("$hash", user.PasswordHash), ("$admin", bootstrap));
            Execute(db, "INSERT INTO Snapshots(UserId,Revision,Payload) VALUES($id,0,'{\"notes\":[],\"taskLists\":[]}')", ("$id", user.Id)); tx.Commit(); return true;
        }
        catch (SqliteException ex) when (ex.SqliteErrorCode == 19) { return false; }
    }
    public LoginResult? CreateSession(User user, string kind = "client")
    {
        var token = Convert.ToHexString(RandomNumberGenerator.GetBytes(32)); var now = DateTimeOffset.UtcNow;
        var expires = kind == "web" ? now.AddHours(8) : now.AddDays(30);
        using var db = Open(); using var tx = db.BeginTransaction();
        Execute(db, "DELETE FROM Sessions WHERE ExpiresAt <= $now", ("$now", now.ToUnixTimeSeconds()));
        var count = Execute(db, "INSERT INTO Sessions(TokenHash,UserId,ExpiresAt,Kind,Id,CreatedAt) SELECT $hash,Id,$expires,$kind,$sid,$now FROM Users WHERE Id=$user AND PasswordHash=$password AND Disabled=0", ("$hash", TokenHash(token)), ("$user", user.Id), ("$expires", expires.ToUnixTimeSeconds()), ("$kind", kind), ("$sid", Guid.NewGuid().ToString("N")), ("$now", now.ToUnixTimeSeconds()), ("$password", user.PasswordHash));
        tx.Commit(); return count == 1 ? new(user.Id, user.Username, token, expires) : null;
    }
    public string? Authenticate(string token, string kind = "client")
    {
        if (token.Length != 64) return null;
        using var db = Open(); using var cmd = Command(db, "SELECT u.Id FROM Sessions s JOIN Users u ON u.Id=s.UserId WHERE TokenHash=$hash AND ExpiresAt>$now AND Kind=$kind AND Disabled=0", ("$hash", TokenHash(token)), ("$now", DateTimeOffset.UtcNow.ToUnixTimeSeconds()), ("$kind", kind)); return cmd.ExecuteScalar() as string;
    }
    public void Revoke(string token) { using var db = Open(); Execute(db, "DELETE FROM Sessions WHERE TokenHash=$hash", ("$hash", TokenHash(token))); }
    public record AccountInfo(string Id, string Username, bool IsAdmin, bool Disabled, long Revision, long? UpdatedAt, long Bytes, long Sessions);
    public List<AccountInfo> Accounts(string search = "", string? id = null)
    {
        using var db = Open(); using var cmd = Command(db, """
            SELECT u.Id,u.Username,u.IsAdmin,u.Disabled,p.Revision,p.UpdatedAt,length(CAST(p.Payload AS BLOB)),
            (SELECT COUNT(*) FROM Sessions s WHERE s.UserId=u.Id AND s.ExpiresAt>$now)
            FROM Users u JOIN Snapshots p ON p.UserId=u.Id WHERE ($id IS NULL OR u.Id=$id) AND instr(u.NormalizedName,$q)>0 ORDER BY u.NormalizedName LIMIT 201
            """, ("$id", id), ("$q", search.ToUpperInvariant()), ("$now", DateTimeOffset.UtcNow.ToUnixTimeSeconds()));
        using var r = cmd.ExecuteReader(); var rows = new List<AccountInfo>(); while (r.Read()) rows.Add(new(r.GetString(0), r.GetString(1), r.GetBoolean(2), r.GetBoolean(3), r.GetInt64(4), r.IsDBNull(5) ? null : r.GetInt64(5), r.GetInt64(6), r.GetInt64(7))); return rows;
    }
    public record SessionInfo(string Id, string Kind, long? CreatedAt, long ExpiresAt, bool Current);
    public List<SessionInfo> Sessions(string id, string token)
    {
        using var db = Open(); using var cmd = Command(db, "SELECT Id,Kind,CreatedAt,ExpiresAt,TokenHash FROM Sessions WHERE UserId=$id AND ExpiresAt>$now ORDER BY ExpiresAt DESC", ("$id", id), ("$now", DateTimeOffset.UtcNow.ToUnixTimeSeconds())); using var r = cmd.ExecuteReader(); var rows = new List<SessionInfo>(); while (r.Read()) rows.Add(new(r.GetString(0), r.GetString(1), r.IsDBNull(2) ? null : r.GetInt64(2), r.GetInt64(3), r.GetString(4) == TokenHash(token))); return rows;
    }
    public void RevokeSession(string userId, string sessionId) { using var db = Open(); Execute(db, "DELETE FROM Sessions WHERE UserId=$id AND Id=$sid", ("$id", userId), ("$sid", sessionId)); }
    public void RevokeOthers(string userId, string token) { using var db = Open(); Execute(db, "DELETE FROM Sessions WHERE UserId=$id AND TokenHash<>$hash", ("$id", userId), ("$hash", TokenHash(token))); }
    // 管理员账号不允许从网页禁用或删除，避免锁死唯一管理入口。
    public bool SetDisabled(string id, bool disabled) { using var db = Open(); using var tx = db.BeginTransaction(); var n = Execute(db, "UPDATE Users SET Disabled=$disabled WHERE Id=$id AND IsAdmin=0", ("$id", id), ("$disabled", disabled)); if (n > 0 && disabled) Execute(db, "DELETE FROM Sessions WHERE UserId=$id", ("$id", id)); tx.Commit(); return n > 0; }
    public bool ChangePassword(string id, string hash, string? expectedHash = null)
    {
        using var db = Open(); using var tx = db.BeginTransaction(); var n = Execute(db, "UPDATE Users SET PasswordHash=$hash WHERE Id=$id AND Disabled=0 AND ($old IS NULL OR PasswordHash=$old)", ("$hash", hash), ("$id", id), ("$old", expectedHash)); if (n > 0) Execute(db, "DELETE FROM Sessions WHERE UserId=$id", ("$id", id)); tx.Commit(); return n > 0;
    }
    public bool DeleteUser(string id, string confirmation) { using var db = Open(); return Execute(db, "DELETE FROM Users WHERE Id=$id AND Username=$name AND IsAdmin=0", ("$id", id), ("$name", confirmation)) > 0; }
    public RemoteSnapshot Read(string userId)
    {
        using var db = Open(); using var cmd = Command(db, "SELECT Revision,Payload FROM Snapshots WHERE UserId=$id", ("$id", userId)); using var r = cmd.ExecuteReader(); if (!r.Read()) throw new InvalidOperationException("Account snapshot missing."); return new(r.GetInt64(0), System.Text.Json.JsonSerializer.Deserialize<SyncData>(r.GetString(1), SnapshotTools.Json)!);
    }
    public bool Write(string userId, UploadSnapshot upload)
    {
        using var db = Open(); return Execute(db, "UPDATE Snapshots SET Revision=Revision+1,Payload=$payload,UpdatedAt=$now WHERE UserId=$id AND Revision=$revision AND EXISTS(SELECT 1 FROM Users WHERE Id=$id AND Disabled=0)", ("$payload", System.Text.Json.JsonSerializer.Serialize(upload.Data, SnapshotTools.Json)), ("$now", DateTimeOffset.UtcNow.ToUnixTimeSeconds()), ("$id", userId), ("$revision", upload.ExpectedRevision)) == 1;
    }
    private static string TokenHash(string token) => Convert.ToHexString(SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(token)));
}
