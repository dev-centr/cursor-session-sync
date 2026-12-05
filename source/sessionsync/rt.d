module sessionsync.rt;

/// Pull in tgc registration. `Tgc_default` on this package selects the collector.
public import tgc.gcobj;

version (Tgc_default)
{
    extern (C) __gshared string[] rt_options = ["gcopt=gc:tgc"];
}
