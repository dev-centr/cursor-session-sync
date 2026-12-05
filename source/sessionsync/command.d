module sessionsync.command;

version (Windows):

import sessionsync.policy;
import sessionsync.redact;
import sessionsync.versionboundary;
import sessionsync.winenv;
import sessionsync.wininstall;
import sessionsync.winstore;
import std.file : exists, mkdirRecurse, readText, thisExePath, write;
import std.path : absolutePath, buildNormalizedPath, buildPath, dirName;
import std.stdio : stderr, writeln;
import std.string : strip;

enum embeddedPolicy = import("policy.sdl");

int runCommand(string[] args)
{
    string policyArg;
    bool verify;
    string cmd = "sync";
    for (size_t i = 1; i < args.length; ++i)
    {
        auto a = args[i];
        if (a == "--verify")
            verify = true;
        else if (a == "--policy" && i + 1 < args.length)
            policyArg = args[++i];
        else if (a == "--version" || a == "version")
            cmd = "version";
        else if (a == "status" || a == "install" || a == "sync")
            cmd = a;
        else
        {
            stderr.writeln("Unknown argument. Run: cursor-session-sync help");
            return 1;
        }
    }
    if (cmd == "version")
    {
        writeln("0.1.0");
        return 0;
    }
    if (cmd == "install")
        return installCommand(ensurePolicy(policyArg), embeddedPolicy);
    if (cmd == "status")
        return runStatus(policyArg);
    return runSync(policyArg, verify);
}

private int runStatus(string policyArg)
{
    auto ver = cliVersion();
    if (ver.length == 0)
        return 1;
    auto path = ensurePolicy(policyArg);
    auto policy = parsePolicy(readText(path));
    auto idx = policy.covering("worker-secret", ver);
    auto probe = probeWorkerSecret();
    auto key = readUserKey();
    scope (exit)
        wipe(key);
    writeln("CLI ", ver);
    if (idx < 0)
        writeln("This CLI build is older than the first boundary.");
    else
    {
        auto b = policy.boundaries[idx];
        writeln("Boundary ", b.name, " since ", b.since, " (", b.status, ")");
    }
    writeln("Secret prefix ", probe.prefix);
    if (key.length == 0)
        writeln("User key absent");
    else
        writeln("User key present, length ", key.length, ", prefix ", className(keyClass(key)));
    if (key.length)
    {
        auto email = confirmStatus(key);
        if (email.length)
            writeln("Signed in as ", email);
        else
            writeln("The saved key did not confirm the account.");
    }
    writeln("The API key was not printed.");
    return 0;
}

private int runSync(string policyArg, bool verify)
{
    auto ver = cliVersion();
    if (ver.length == 0)
        return 1;
    auto path = ensurePolicy(policyArg);
    auto policy = parsePolicy(readText(path));
    auto probe = probeWorkerSecret();
    if (probe.prefix == "unread" && probe.error.length)
        stderr.writeln(probe.error);
    auto key = readUserKey();
    scope (exit)
        wipe(key);
    string email;
    auto envWorks = false;
    if (key.length)
    {
        email = confirmStatus(key);
        envWorks = email.length > 0;
    }
    auto plan = decide(policy, ver, probe.prefix, envWorks);
    if (plan.changed)
        savePolicy(path, policy);
    if (plan.action == "stop" || plan.action == "keep" || (plan.action == "use" && !verify))
    {
        if (email.length)
            writeln("Signed in as ", email);
        writeln(plan.message);
        if (plan.code == 0)
        {
            writeln("The API key was not printed.");
            remember(email, ver, key.length, className(keyClass(key)),
                    plan.action == "use" ? "existing" : "kept");
        }
        return plan.code;
    }

    char[] recovered;
    try
        recovered = readWorkerKey();
    catch (Exception e)
    {
        stderr.writeln(e.msg);
        return 1;
    }
    scope (exit)
        wipe(recovered);
    if (!looksLikeApiKey(recovered))
    {
        if (suspendFrom(policy, ver, probe.prefix, "not-an-api-key"))
            savePolicy(path, policy);
        auto previous = key.dup;
        scope (exit)
            wipe(previous);
        stderr.writeln("The desktop secret is not an API key. Recovery is suspended for this build.");
        return 10;
    }

    auto previous = key.dup;
    scope (exit)
        wipe(previous);
    try
        writeUserKey(recovered);
    catch (Exception e)
    {
        stderr.writeln(e.msg);
        return 1;
    }
    broadcastEnvironment();
    auto confirmed = confirmStatus(recovered);
    if (confirmed.length == 0)
    {
        if (previous.length)
            writeUserKey(previous);
        else
            deleteUserKey();
        broadcastEnvironment();
        stderr.writeln("Cursor CLI did not confirm the account. The previous user key was restored.");
        return 1;
    }
    writeln("Signed in as ", confirmed);
    writeln(plan.message);
    writeln("The API key was not printed.");
    writeln("Open a new terminal if this one was already open.");
    remember(confirmed, ver, recovered.length, className(keyClass(recovered)),
            verify ? "refreshed" : "recovered");
    return 0;
}

private void remember(string email, string ver, size_t keyLen, string keyCls, string recovery)
{
    import std.conv : to;
    import std.datetime.systime : Clock;
    import std.process : environment;
    auto root = environment.get("LOCALAPPDATA");
    if (root.length == 0)
        return;
    auto dir = buildPath(root, "AgentWorkspace", "utilities", "cursor-session-sync");
    try
    {
        mkdirRecurse(dir);
        auto body = "{\n"
            ~ "  \"email\": \"" ~ jsonEscape(email) ~ "\",\n"
            ~ "  \"cli\": \"" ~ jsonEscape(ver) ~ "\",\n"
            ~ "  \"keyLength\": " ~ to!string(keyLen) ~ ",\n"
            ~ "  \"keyClass\": \"" ~ jsonEscape(keyCls) ~ "\",\n"
            ~ "  \"recovery\": \"" ~ jsonEscape(recovery) ~ "\",\n"
            ~ "  \"lastSync\": \"" ~ Clock.currTime.toISOExtString() ~ "\"\n"
            ~ "}\n";
        write(buildPath(dir, "session.json"), body);
    }
    catch (Exception)
    {
    }
}

private string confirmStatus(scope const(char)[] secret)
{
    import std.process : Config, environment, execute;
    auto env = environment.toAA();
    env["CURSOR_API_KEY"] = secret.idup;
    try
    {
        auto ran = execute(["agent", "status"], env, Config.none, 65_536);
        env.remove("CURSOR_API_KEY");
        return emailFrom(ran.output, secret);
    }
    catch (Exception)
    {
        env.remove("CURSOR_API_KEY");
        return null;
    }
}

private string emailFrom(string text, scope const(char)[] secret)
{
    auto clean = redact(text, secret);
    enum mark = "Logged in as ";
    foreach (line; linesOf(clean))
    {
        auto i = indexOfMark(line, mark);
        if (i < 0)
            continue;
        auto rest = line[i + mark.length .. $].strip;
        if (rest.length == 0 || rest == "[redacted]")
            return null;
        return rest;
    }
    return null;
}

private ptrdiff_t indexOfMark(string line, string mark)
{
    if (mark.length == 0 || line.length < mark.length)
        return -1;
    foreach (i; 0 .. line.length - mark.length + 1)
        if (line[i .. i + mark.length] == mark)
            return i;
    return -1;
}

private string cliVersion()
{
    auto output = runVersion(["agent", "--version"]);
    if (output.length == 0)
        output = runVersion(["cursor-agent", "--version"]);
    if (output.length == 0)
    {
        stderr.writeln("Cursor CLI is not on PATH. Install it, then run cursor-session-sync again.");
        return null;
    }
    auto ver = scanVersion(output);
    if (ver.length == 0)
        stderr.writeln("The CLI version could not be read.");
    return ver;
}

private string runVersion(string[] args)
{
    import std.process : Config, execute;
    try
    {
        auto ran = execute(args, null, Config.none, 8192);
        return ran.output;
    }
    catch (Exception)
        return null;
}

private string scanVersion(string text)
{
    size_t i;
    while (i < text.length)
    {
        while (i < text.length && text[i] <= ' ')
            ++i;
        auto start = i;
        while (i < text.length && text[i] > ' ')
            ++i;
        if (start == i)
            break;
        int ymd;
        if (versionDate(text[start .. i], ymd))
            return text[start .. i].idup;
    }
    return null;
}

private string ensurePolicy(string override_)
{
    auto path = locatePolicy(override_);
    if (!exists(path))
    {
        auto dir = dirName(path);
        if (dir.length && !exists(dir))
            mkdirRecurse(dir);
        write(path, embeddedPolicy);
    }
    return path;
}

private string locatePolicy(string override_)
{
    if (override_.length)
        return buildNormalizedPath(absolutePath(override_));
    auto beside = buildPath(dirName(thisExePath()), "policy.sdl");
    if (exists(beside))
        return beside;
    if (exists("policy.sdl"))
        return buildNormalizedPath(absolutePath("policy.sdl"));
    return buildNormalizedPath(absolutePath("policy.sdl"));
}

private void savePolicy(string path, Policy policy)
{
    auto text = serializePolicy(policy);
    write(path, text);
    stderr.writeln("Updated ", path);
    auto note = buildPath(dirName(thisExePath()), "source-repo.txt");
    if (!exists(note))
        return;
    auto dir = readText(note).strip;
    if (dir.length == 0)
        return;
    auto other = buildPath(dir, "policy.sdl");
    if (buildNormalizedPath(other) == buildNormalizedPath(path))
        return;
    if (!exists(dir))
        return;
    write(other, text);
    stderr.writeln("Updated ", other);
}

private string className(KeyClass k)
{
    final switch (k)
    {
    case KeyClass.none:
        return "absent";
    case KeyClass.crsr:
        return "crsr_";
    case KeyClass.cursor:
        return "cursor_";
    case KeyClass.other:
        return "other";
    }
}

private string jsonEscape(string s)
{
    import std.array : appender;
    auto app = appender!string();
    foreach (c; s)
    {
        if (c == '\\' || c == '"')
            app.put('\\');
        if (c >= ' ' && c != 0x7f)
            app.put(c);
    }
    return app.data;
}

private auto linesOf(string text)
{
    import std.string : splitLines;
    return splitLines(text);
}
