module sessionsync.redact;

string redact(string text, scope const(char)[] secret)
{
    if (secret.length < 8)
        return text;
    return text.replace(secret, "[redacted]");
}

private string replace(string text, scope const(char)[] from, string to)
{
    import std.array : appender;
    if (from.length == 0)
        return text;
    auto app = appender!string();
    size_t i;
    while (i < text.length)
    {
        if (i + from.length <= text.length && text[i .. i + from.length] == from)
        {
            app.put(to);
            i += from.length;
        }
        else
        {
            app.put(text[i]);
            ++i;
        }
    }
    return app.data;
}

void wipe(scope char[] s) @nogc nothrow
{
    foreach (ref c; s)
        c = 0;
}

void wipe(scope ubyte[] s) @nogc nothrow
{
    foreach (ref b; s)
        b = 0;
}

unittest
{
    import std.algorithm.searching : canFind;

    auto hidden = redact("prefix crsr_abcdefghijklmnopqrstuvwxyz suffix",
            "crsr_abcdefghijklmnopqrstuvwxyz");
    assert(hidden == "prefix [redacted] suffix");
    assert(!canFind(hidden, "crsr_abc"));
}
