module sessionsync.versionboundary;

/// Cursor CLI versions look like `2026.08.11-e8db854`. Boundaries compare the date.
@nogc nothrow bool versionDate(scope const(char)[] v, out int ymd)
{
    if (v.length < 10 || v[4] != '.' || v[7] != '.')
        return false;
    int y, m, d;
    if (!digits(v[0 .. 4], y) || !digits(v[5 .. 7], m) || !digits(v[8 .. 10], d))
        return false;
    if (m < 1 || m > 12 || d < 1 || d > 31)
        return false;
    ymd = y * 10_000 + m * 100 + d;
    return true;
}

@nogc nothrow int cmpVersionDate(scope const(char)[] a, scope const(char)[] b)
{
    int da, db;
    const oa = versionDate(a, da);
    const ob = versionDate(b, db);
    if (!oa && !ob)
        return 0;
    if (!oa)
        return -1;
    if (!ob)
        return 1;
    if (da < db)
        return -1;
    if (da > db)
        return 1;
    return 0;
}

/// `until` is exclusive by date. An empty `until` stays open.
@nogc nothrow bool versionInBoundary(scope const(char)[] version_, scope const(char)[] since,
        scope const(char)[] until_)
{
    if (cmpVersionDate(version_, since) < 0)
        return false;
    if (until_.length == 0)
        return true;
    return cmpVersionDate(version_, until_) < 0;
}

@nogc nothrow bool looksLikeApiKey(scope const(char)[] s)
{
    if (s.length < 20)
        return false;
    foreach (c; s)
        if (c <= ' ' || c > 127)
            return false;
    if (s.length >= 5 && s[0 .. 5] == "crsr_")
        return true;
    if (s.length >= 7 && s[0 .. 7] == "cursor_")
        return true;
    return false;
}

enum KeyClass
{
    none,
    crsr,
    cursor,
    other
}

@nogc nothrow KeyClass keyClass(scope const(char)[] s)
{
    if (s.length >= 5 && s[0 .. 5] == "crsr_")
        return KeyClass.crsr;
    if (s.length >= 7 && s[0 .. 7] == "cursor_")
        return KeyClass.cursor;
    if (s.length == 0)
        return KeyClass.none;
    return KeyClass.other;
}

@nogc nothrow bool digits(scope const(char)[] s, out int n)
{
    if (s.length == 0)
        return false;
    int v;
    foreach (c; s)
    {
        if (c < '0' || c > '9')
            return false;
        v = v * 10 + (c - '0');
    }
    n = v;
    return true;
}

unittest
{
    int ymd;
    assert(versionDate("2026.08.11-e8db854", ymd));
    assert(ymd == 20260811);
    assert(!versionDate("nope", ymd));
    assert(cmpVersionDate("2026.09.01-aaaa", "2026.08.11-bbbb") > 0);
    assert(cmpVersionDate("2026.08.11-ffff", "2026.08.11-0000") == 0);
    assert(versionInBoundary("2026.10.02-abcd", "2026.08.11-e8db854", ""));
    assert(!versionInBoundary("2026.07.01-abcd", "2026.08.11-e8db854", ""));
    assert(versionInBoundary("2026.11.01-abcd", "2026.08.11-e8db854", "2026.12.20-ffff"));
    assert(!versionInBoundary("2026.12.20-ffff", "2026.08.11-e8db854", "2026.12.20-ffff"));
    assert(looksLikeApiKey("crsr_abcdefghijklmnopqrstuvwxyz"));
    assert(!looksLikeApiKey("short"));
    assert(keyClass("crsr_abcdefghijklmnopqrstuvwxyz") == KeyClass.crsr);
}
