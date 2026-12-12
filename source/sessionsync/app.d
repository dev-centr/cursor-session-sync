module sessionsync.app;

import sessionsync.rt;
import prohelp.config;
import prohelp.intercept;
import std.stdio : stderr;

enum helpText = import("help.sdl");

int main(string[] args)
{
    version (unittest)
        return 0;
    else
    {
        auto helpResult = interceptHelp(args, InterceptConfig.fromContent(helpText, "help.sdl"));
        if (helpResult.consumed)
            return helpResult.exitCode;
        version (Windows)
        {
            import sessionsync.command : runCommand;
            return runCommand(args);
        }
        else
        {
            stderr.writeln("cursor-session-sync runs on Windows, where the desktop secret store is.");
            return 1;
        }
    }
}

unittest
{
    assert(tgcActive());
}
