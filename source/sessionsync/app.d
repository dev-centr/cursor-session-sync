module sessionsync.app;

import sessionsync.rt;
import prohelp.config;
import prohelp.intercept;
import std.stdio : stderr;
import dui.cli_launch : CliLaunchSpec;
import dui.window.cli_launch_window : runCliWithLaunchWindow;
import tgc.gcobj;

enum helpText = import("help.kdl");

int main(string[] args)
{
    version (unittest)
        return 0;
    else
    {
        CliLaunchSpec spec;
        spec.toolName = "Cursor Session Sync";
        return runCliWithLaunchWindow(spec, () => runSessionSyncCli(args));
    }
}

int runSessionSyncCli(string[] args)
{
        auto helpResult = interceptHelp(args, InterceptConfig.fromContent(helpText, "help.kdl"));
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

unittest
{
    assert(tgcActive());
}
