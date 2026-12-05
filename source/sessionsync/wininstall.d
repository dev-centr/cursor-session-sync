module sessionsync.wininstall;

version (Windows):

import std.algorithm.searching : canFind;
import std.ascii : LetterCase;
import std.digest : Order, toHexString;
import std.digest.sha : sha256Of;
import std.file : copy, exists, mkdirRecurse, read, readText, remove, thisExePath, write;
import std.path : buildNormalizedPath, buildPath, dirName;
import std.process : environment;
import std.stdio : stderr, writeln;
import std.string : replace;

int installCommand(string policyPath, string embeddedPolicy)
{
    auto local = environment.get("LOCALAPPDATA");
    auto user = environment.get("USERPROFILE");
    if (local.length == 0 || user.length == 0)
    {
        stderr.writeln("LOCALAPPDATA or USERPROFILE is not set.");
        return 1;
    }
    auto destDir = buildPath(local, "AgentWorkspace", "utilities", "cursor-session-sync");
    mkdirRecurse(destDir);
    auto destExe = buildPath(destDir, "cursor-session-sync.exe");
    auto src = thisExePath();
    if (buildNormalizedPath(src) != buildNormalizedPath(destExe))
        copyOver(src, destExe);
    auto destPolicy = buildPath(destDir, "policy.sdl");
    if (policyPath.length && exists(policyPath))
        copyOver(policyPath, destPolicy);
    else
        write(destPolicy, embeddedPolicy);
    if (policyPath.length && exists(policyPath))
    {
        auto srcDir = buildNormalizedPath(dirName(policyPath));
        if (srcDir != buildNormalizedPath(destDir))
            write(buildPath(destDir, "source-repo.txt"), srcDir ~ "\n");
    }

    auto shimDir = buildPath(user, ".local", "bin");
    auto dispatcher = buildPath(shimDir, "ibex.exe");
    if (!exists(dispatcher))
        dispatcher = buildPath(shimDir, "rundock.exe");
    if (!exists(dispatcher))
    {
        writeln("Installed the program at:");
        writeln(destExe);
        writeln("The OpenShell shim dispatcher was not in .local\\bin, so the command name was not registered.");
        return 0;
    }
    if (!exists(shimDir))
        mkdirRecurse(shimDir);
    auto shimExe = buildPath(shimDir, "cursor-session-sync.exe");
    auto shimKdl = buildPath(shimDir, "cursor-session-sync.shim.kdl");
    if (exists(shimKdl))
    {
        auto text = readText(shimKdl);
        if (!text.canFind(`owner "cursor-session-sync"`))
        {
            stderr.writeln("A cursor-session-sync shim already exists and this package does not own it.");
            return 1;
        }
    }
    else if (exists(shimExe) && sha(shimExe) != sha(dispatcher))
    {
        stderr.writeln("cursor-session-sync.exe is already in the shim folder and this package does not own it.");
        return 1;
    }
    copyOver(dispatcher, shimExe);
    write(shimKdl, shimText(destExe, sha(destExe)));
    writeln("Installed cursor-session-sync.");
    writeln("Run: cursor-session-sync");
    return 0;
}

private void copyOver(string from, string to)
{
    if (exists(to))
        remove(to);
    copy(from, to);
}

private string sha(string path)
{
    return sha256Of(cast(const(ubyte)[]) read(path)).toHexString!(Order.increasing, LetterCase.lower).idup;
}

private string shimText(string target, string hash)
{
    return "shim version=1 {\n"
        ~ "    command \"cursor-session-sync\"\n"
        ~ "    target \"" ~ target.replace("\\", "\\\\") ~ "\"\n"
        ~ "    owner \"cursor-session-sync\"\n"
        ~ "    package \"org.devcentr.cursor-session-sync\"\n"
        ~ "    package-version \"0.1.0\"\n"
        ~ "    working-dir \"inherit\"\n"
        ~ "    sha256 \"" ~ hash ~ "\"\n"
        ~ "}\n";
}

