module sessionsync.winstore;

version (Windows):

import sessionsync.redact : wipe;
import core.sys.windows.bcrypt;
import core.sys.windows.ntdef : NTSTATUS;
import core.sys.windows.wincrypt : DATA_BLOB;
import core.sys.windows.winbase : LoadLibraryW, GetProcAddress, LocalFree;
import core.sys.windows.windef : DWORD, BYTE, ULONG;
import core.sys.windows.winnt : PUCHAR;
import std.base64 : Base64;
import std.exception : enforce;
import std.file : exists, readText;
import std.json;
import std.path : buildPath;
import std.process : environment;
import std.string : toStringz;

enum workerItem = `secret://{"extensionId":"anysphere.cursor-agent-worker","key":"cursor-agent-worker.apiKey"}`;

struct Probe
{
    string prefix;
    string error;
}

Probe probeWorkerSecret()
{
    try
    {
        auto item = readItem(workerItem);
        if (!item.found)
            return Probe("missing");
        auto bytes = bufferData(item.text);
        if (bytes.length == 0)
            return Probe("other");
        return Probe(prefixOf(bytes));
    }
    catch (Exception e)
    {
        return Probe("unread", e.msg);
    }
}

char[] readWorkerKey()
{
    auto item = readItem(workerItem);
    if (!item.found)
        throw new Exception("The desktop worker secret is not in the state database.");
    auto blob = bufferData(item.text);
    scope (exit)
        wipe(blob);
    if (blob.length == 0)
        throw new Exception("The desktop worker secret is not a buffer.");
    auto aes = aesKey();
    scope (exit)
        wipe(aes);
    return decryptBlob(aes, blob);
}

private struct Item
{
    bool found;
    string text;
}

private struct Gcm
{
    ubyte[] ct;
    ubyte[] tag;
}

private string cursorRoot()
{
    auto appdata = environment.get("APPDATA");
    if (appdata.length == 0)
        throw new Exception("APPDATA is not set.");
    return buildPath(appdata, "Cursor");
}

private Item readItem(string key)
{
    auto dbPath = buildPath(cursorRoot(), "User", "globalStorage", "state.vscdb");
    if (!exists(dbPath))
        return Item(false);
    auto db = openDb(dbPath);
    scope (exit)
        sqlite.close(db);
    return queryItem(db, key);
}

private ubyte[] aesKey()
{
    auto path = buildPath(cursorRoot(), "Local State");
    if (!exists(path))
        throw new Exception("Cursor Local State is missing.");
    string encoded;
    try
        encoded = parseJSON(readText(path))["os_crypt"]["encrypted_key"].str;
    catch (Exception)
        throw new Exception("Cursor Local State could not be read.");
    auto raw = Base64.decode(encoded);
    scope (exit)
        wipe(raw);
    if (raw.length < 6 || raw[0 .. 5] != cast(const(ubyte)[]) "DPAPI")
        throw new Exception("Cursor Local State secret key is not in the expected form.");
    auto payload = raw[5 .. $];
    DATA_BLOB input;
    input.cbData = cast(DWORD) payload.length;
    input.pbData = payload.ptr;
    DATA_BLOB output;
    if (CryptUnprotectData(&input, null, null, null, null, 0, &output) == 0)
        throw new Exception("The desktop secret key could not be unprotected.");
    scope (exit)
    {
        if (output.pbData !is null && output.cbData > 0)
            wipe(output.pbData[0 .. output.cbData]);
        if (output.pbData !is null)
            LocalFree(cast(void*) output.pbData);
    }
    if (output.cbData != 32 || output.pbData is null)
        throw new Exception("The desktop secret key has an unexpected length.");
    return output.pbData[0 .. 32].dup;
}

private char[] decryptBlob(const(ubyte)[] key, const(ubyte)[] blob)
{
    if (blob.length < 31 || blob[0 .. 3] != cast(const(ubyte)[]) "v10")
        throw new Exception("The desktop worker secret is not a v10 blob.");
    auto nonce = blob[3 .. 15].dup;
    auto tag = blob[$ - 16 .. $].dup;
    auto ct = blob[15 .. $ - 16].dup;
    scope (exit)
    {
        wipe(nonce);
        wipe(tag);
        wipe(ct);
    }
    auto plain = gcm(false, key, nonce, ct, tag);
    while (plain.length && plain[$ - 1] == 0)
        plain = plain[0 .. $ - 1];
    return cast(char[]) plain;
}

private ubyte[] bufferData(string jsonText)
{
    try
    {
        auto j = parseJSON(jsonText);
        if (j.type != JSONType.object || "type" !in j || j["type"].str != "Buffer")
            return null;
        if ("data" !in j || j["data"].type != JSONType.array)
            return null;
        ubyte[] bytes;
        foreach (v; j["data"].array)
        {
            if (v.type != JSONType.integer)
                return null;
            auto n = v.integer;
            if (n < 0 || n > 255)
                return null;
            bytes ~= cast(ubyte) n;
        }
        return bytes;
    }
    catch (Exception)
        return null;
}

private string prefixOf(const(ubyte)[] bytes)
{
    if (bytes.length < 3)
        return "other";
    foreach (i; 0 .. 3)
        if (bytes[i] < 0x20 || bytes[i] > 0x7e)
            return "other";
    char[3] p = [cast(char) bytes[0], cast(char) bytes[1], cast(char) bytes[2]];
    return p[].idup;
}

private void check(NTSTATUS status, string what)
{
    if (status >= 0)
        return;
    import std.format : format;
    throw new Exception(what ~ " failed (" ~ format("%08X", cast(uint) status) ~ ")");
}

private ubyte[] gcm(bool encrypt, const(ubyte)[] key, const(ubyte)[] nonce, const(ubyte)[] input, ref ubyte[] tag)
{
    if (tag.length != 16)
        tag.length = 16;
    BCRYPT_ALG_HANDLE alg;
    BCRYPT_KEY_HANDLE hkey;
    ubyte[] obj;
    scope (exit)
    {
        if (hkey)
            BCryptDestroyKey(hkey);
        if (alg)
            BCryptCloseAlgorithmProvider(alg, 0);
        wipe(obj);
    }
    check(BCryptOpenAlgorithmProvider(&alg, BCRYPT_AES_ALGORITHM.ptr, null, 0), "AES");
    wstring mode = "ChainingModeGCM\0"w;
    check(BCryptSetProperty(alg, BCRYPT_CHAINING_MODE.ptr, cast(PUCHAR) mode.ptr,
            cast(ULONG)(mode.length * wchar.sizeof), 0), "AES mode");
    ULONG objLen, copied;
    check(BCryptGetProperty(alg, BCRYPT_OBJECT_LENGTH.ptr, cast(PUCHAR) &objLen,
            objLen.sizeof, &copied, 0), "AES object");
    obj = new ubyte[objLen];
    check(BCryptGenerateSymmetricKey(alg, &hkey, obj.ptr, objLen,
            cast(PUCHAR) key.ptr, cast(ULONG) key.length, 0), "AES key");
    BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info;
    BCRYPT_INIT_AUTH_MODE_INFO(info);
    auto nonceMut = nonce.dup;
    scope (exit)
        wipe(nonceMut);
    info.pbNonce = nonceMut.ptr;
    info.cbNonce = cast(ULONG) nonceMut.length;
    info.pbTag = tag.ptr;
    info.cbTag = cast(ULONG) tag.length;
    auto output = new ubyte[input.length];
    ULONG produced;
    if (encrypt)
        check(BCryptEncrypt(hkey, cast(PUCHAR) input.ptr, cast(ULONG) input.length, &info,
                null, 0, output.ptr, cast(ULONG) output.length, &produced, 0), "AES encrypt");
    else
        check(BCryptDecrypt(hkey, cast(PUCHAR) input.ptr, cast(ULONG) input.length, &info,
                null, 0, output.ptr, cast(ULONG) output.length, &produced, 0), "AES decrypt");
    if (produced > output.length)
        throw new Exception("AES output was larger than the buffer.");
    output.length = produced;
    return output;
}

extern (Windows) int CryptUnprotectData(DATA_BLOB* pDataIn, wchar** ppszDataDescr,
        DATA_BLOB* pOptionalEntropy, void* pvReserved, void* pPromptStruct, DWORD dwFlags,
        DATA_BLOB* pDataOut);

pragma(lib, "crypt32");

private struct Sqlite
{
    extern (C) alias OpenFn = int function(const(char)*, void**, int, const(char)*);
    extern (C) alias CloseFn = int function(void*);
    extern (C) alias PrepareFn = int function(void*, const(char)*, int, void**, const(char)**);
    extern (C) alias BindFn = int function(void*, int, const(char)*, int, void*);
    extern (C) alias StepFn = int function(void*);
    extern (C) alias TextFn = const(ubyte)* function(void*, int);
    extern (C) alias BytesFn = int function(void*, int);
    extern (C) alias FinalizeFn = int function(void*);

    OpenFn openFn;
    CloseFn closeFn;
    PrepareFn prepareFn;
    BindFn bindFn;
    StepFn stepFn;
    TextFn textFn;
    BytesFn bytesFn;
    FinalizeFn finalizeFn;
    bool ready;

    void load()
    {
        if (ready)
            return;
        auto lib = LoadLibraryW("winsqlite3"w.ptr);
        if (lib is null)
            throw new Exception("winsqlite3.dll is not available.");
        openFn = cast(OpenFn) GetProcAddress(lib, "sqlite3_open_v2");
        closeFn = cast(CloseFn) GetProcAddress(lib, "sqlite3_close");
        prepareFn = cast(PrepareFn) GetProcAddress(lib, "sqlite3_prepare_v2");
        bindFn = cast(BindFn) GetProcAddress(lib, "sqlite3_bind_text");
        stepFn = cast(StepFn) GetProcAddress(lib, "sqlite3_step");
        textFn = cast(TextFn) GetProcAddress(lib, "sqlite3_column_text");
        bytesFn = cast(BytesFn) GetProcAddress(lib, "sqlite3_column_bytes");
        finalizeFn = cast(FinalizeFn) GetProcAddress(lib, "sqlite3_finalize");
        if (!openFn || !closeFn || !prepareFn || !bindFn || !stepFn || !textFn || !bytesFn || !finalizeFn)
            throw new Exception("winsqlite3.dll is missing a required entry.");
        ready = true;
    }

    void* open(string path)
    {
        load();
        void* db;
        foreach (flags; [1, 2])
        {
            if (openFn(toStringz(path), &db, flags, null) == 0 && db !is null)
                return db;
            if (db !is null)
            {
                closeFn(db);
                db = null;
            }
        }
        throw new Exception("The desktop state database could not be opened.");
    }

    void close(void* db)
    {
        if (db !is null && closeFn !is null)
            closeFn(db);
    }
}

private __gshared Sqlite sqlite;

private void* openDb(string path)
{
    return sqlite.open(path);
}

private Item queryItem(void* db, string key)
{
    enum sql = "select value from ItemTable where key = ?";
    void* stmt;
    if (sqlite.prepareFn(db, sql.ptr, cast(int) sql.length, &stmt, null) != 0 || stmt is null)
        throw new Exception("The desktop state database could not be read.");
    scope (exit)
        sqlite.finalizeFn(stmt);
    if (sqlite.bindFn(stmt, 1, key.ptr, cast(int) key.length, cast(void*)(-1)) != 0)
        throw new Exception("The desktop state database could not be read.");
    auto step = sqlite.stepFn(stmt);
    if (step == 101)
        return Item(false);
    if (step != 100)
        throw new Exception("The desktop state database could not be read.");
    auto n = sqlite.bytesFn(stmt, 0);
    auto p = sqlite.textFn(stmt, 0);
    if (p is null || n <= 0)
        return Item(false);
    return Item(true, cast(string)(p[0 .. n].dup));
}

unittest
{
    ubyte[32] key;
    key[] = 0x3c;
    auto plain = cast(const(ubyte)[]) "crsr_unittest_key_not_a_secret!!";
    ubyte[12] nonce;
    nonce[] = 7;
    ubyte[] tag = new ubyte[16];
    auto ct = gcm(true, key[], nonce[], plain, tag);
    ubyte[] blob;
    blob ~= cast(ubyte[]) "v10";
    blob ~= nonce[];
    blob ~= ct;
    blob ~= tag;
    auto back = decryptBlob(key[], blob);
    scope (exit)
    {
        wipe(back);
        wipe(ct);
        wipe(tag);
        wipe(blob);
    }
    assert(cast(string) back == "crsr_unittest_key_not_a_secret!!");
}
