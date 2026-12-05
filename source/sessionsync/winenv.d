module sessionsync.winenv;

version (Windows):

import sessionsync.redact : wipe;
import core.sys.windows.windef : DWORD, HKEY, BYTE;
import core.sys.windows.winnt : KEY_QUERY_VALUE, KEY_SET_VALUE;
import core.sys.windows.winreg;
import std.conv : to;
import std.utf : toUTF16;

enum keyName = "CURSOR_API_KEY"w;

char[] readUserKey()
{
    HKEY h;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, "Environment"w.ptr, 0,
            KEY_QUERY_VALUE | KEY_SET_VALUE, &h) != 0)
        throw new Exception("The user environment could not be opened.");
    scope (exit)
        RegCloseKey(h);
    DWORD type, size;
    auto rc = RegQueryValueExW(h, keyName.ptr, null, &type, null, &size);
    if (rc == 2)
        return null;
    if (rc != 0)
        throw new Exception("The user environment could not be read.");
    if (type != REG_SZ || size < 2 || size > 4096)
        return null;
    auto buf = new wchar[size / wchar.sizeof + 1];
    scope (exit)
    {
        foreach (ref u; buf)
            u = 0;
    }
    rc = RegQueryValueExW(h, keyName.ptr, null, &type, buf.ptr, &size);
    if (rc != 0 || type != REG_SZ)
        throw new Exception("The user environment could not be read.");
    auto n = size / wchar.sizeof;
    if (n > buf.length)
        n = buf.length;
    while (n > 0 && buf[n - 1] == 0)
        n--;
    if (n == 0 || n > 512)
        return null;
    auto s = to!string(buf[0 .. n]);
    auto owned = new char[s.length];
    owned[] = s[];
    return owned;
}

void writeUserKey(scope const(char)[] value)
{
    HKEY h;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, "Environment"w.ptr, 0, KEY_SET_VALUE, &h) != 0)
        throw new Exception("The user environment could not be opened.");
    scope (exit)
        RegCloseKey(h);
    auto tmp = toUTF16(value);
    auto units = new wchar[tmp.length + 1];
    units[0 .. tmp.length] = tmp[];
    scope (exit)
    {
        foreach (ref u; units)
            u = 0;
    }
    if (RegSetValueExW(h, keyName.ptr, 0, REG_SZ, cast(const(BYTE)*) units.ptr,
            cast(DWORD)(units.length * wchar.sizeof)) != 0)
        throw new Exception("The user environment could not be updated.");
}

void deleteUserKey()
{
    HKEY h;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, "Environment"w.ptr, 0, KEY_SET_VALUE, &h) != 0)
        return;
    scope (exit)
        RegCloseKey(h);
    RegDeleteValueW(h, keyName.ptr);
}

void broadcastEnvironment()
{
    import std.process : Config, spawnProcess;
    enum script =
        "Add-Type -Namespace Css -Name Env -MemberDefinition '[DllImport(\"user32.dll\", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageTimeout(IntPtr h, uint m, UIntPtr w, string l, uint f, uint t, out UIntPtr r);'; "
        ~ "$r=[UIntPtr]::Zero; [void][Css.Env]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'Environment', 2, 200, [ref]$r)";
    try
        spawnProcess(["powershell.exe", "-NoProfile", "-WindowStyle", "Hidden", "-Command", script],
                null, Config.detached);
    catch (Exception)
    {
    }
}
