module sessionsync.policy;

import kdl;
import sessionsync.versionboundary;
import std.string : indexOf;

struct Boundary
{
    string name;
    string since;
    string until;
    string os;
    string secretPrefix;
    string status;
    string holds;
    string differs;
}

struct Policy
{
    Boundary[] boundaries;

    /// Latest matching `since` wins. `until` is exclusive.
    ptrdiff_t covering(string name, string version_, string osName = "windows") const
    {
        ptrdiff_t best = -1;
        int bestDate = -1;
        foreach (i, ref b; boundaries)
        {
            if (b.name != name)
                continue;
            if (b.os.length && b.os != osName)
                continue;
            if (!versionInBoundary(version_, b.since, b.until))
                continue;
            int d;
            if (!versionDate(b.since, d))
                continue;
            if (best < 0 || d >= bestDate)
            {
                best = cast(ptrdiff_t) i;
                bestDate = d;
            }
        }
        return best;
    }

    string firstSince(string name) const
    {
        string found;
        int best = int.max;
        foreach (ref b; boundaries)
        {
            if (b.name != name)
                continue;
            int d;
            if (!versionDate(b.since, d))
                continue;
            if (d < best)
            {
                best = d;
                found = b.since;
            }
        }
        return found;
    }
}

struct Plan
{
    string action;
    int code;
    string message;
    bool changed;
}

Policy parsePolicy(string text)
{
    Policy p;
    auto doc = parseKdl(text);

    void collect(const KdlNode[] nodes)
    {
        foreach (ref node; nodes)
        {
            if (node.name == "catalog")
            {
                collect(node.children);
                continue;
            }
            if (node.name != "boundary")
                continue;
            Boundary cur;
            if (node.arguments.length > 0 && node.arguments[0].kind == KdlValueKind.string_)
                cur.name = node.arguments[0].asString;
            foreach (ref child; node.children)
            {
                if (child.arguments.length == 0 || child.arguments[0].kind != KdlValueKind.string_)
                    continue;
                auto val = child.arguments[0].asString;
                switch (child.name)
                {
                case "since":
                    cur.since = val;
                    break;
                case "until":
                    cur.until = val;
                    break;
                case "os":
                    cur.os = val;
                    break;
                case "secret-prefix":
                    cur.secretPrefix = val;
                    break;
                case "status":
                    cur.status = val;
                    break;
                case "holds":
                    cur.holds = val;
                    break;
                case "differs":
                    cur.differs = val;
                    break;
                default:
                    break;
                }
            }
            p.boundaries ~= cur;
        }
    }

    collect(doc.nodes);
    return p;
}

string serializePolicy(const Policy p)
{
    KdlDocument doc;
    KdlNode cat;
    cat.name = "catalog";
    cat.arguments = [KdlValue.fromString("cursor-session-sync-policy")];
    cat.properties = [KdlProperty("version", KdlValue.fromString("1"))];
    foreach (ref b; p.boundaries)
    {
        KdlNode bn;
        bn.name = "boundary";
        bn.arguments = [KdlValue.fromString(b.name)];
        void addField(string k, string v)
        {
            if (v.length == 0)
                return;
            KdlNode cn;
            cn.name = k;
            cn.arguments = [KdlValue.fromString(v)];
            bn.children ~= cn;
        }
        addField("since", b.since);
        addField("until", b.until);
        addField("os", b.os);
        addField("secret-prefix", b.secretPrefix);
        addField("status", b.status);
        addField("holds", b.holds);
        addField("differs", b.differs);
        cat.children ~= bn;
    }
    doc.nodes = [cat];
    return writeKdl(doc);
}

/// Close the covering worker-secret row when the store shape changed.
/// Same calendar day updates that row. A later day sets `until` and appends one row.
bool suspendFrom(ref Policy p, string version_, string observedPrefix, string differsNote)
{
    auto idx = p.covering("worker-secret", version_);
    if (idx < 0)
        return false;
    if (p.boundaries[idx].status == "suspended")
        return false;
    int sinceY, verY;
    if (!versionDate(p.boundaries[idx].since, sinceY) || !versionDate(version_, verY))
        return false;
    if (verY < sinceY)
        return false;
    if (verY == sinceY)
    {
        p.boundaries[idx].status = "suspended";
        p.boundaries[idx].secretPrefix = observedPrefix;
        p.boundaries[idx].differs = differsNote;
        p.boundaries[idx].holds = "The desktop secret store no longer matches this boundary. Recovery stays off.";
        return true;
    }
    p.boundaries[idx].until = version_;
    Boundary n;
    n.name = "worker-secret";
    n.since = version_;
    n.os = "windows";
    n.secretPrefix = observedPrefix;
    n.status = "suspended";
    n.differs = differsNote;
    n.holds = "The desktop secret store no longer matches the previous boundary. Recovery stays off.";
    p.boundaries ~= n;
    return true;
}

Plan decide(ref Policy policy, string version_, string secretPrefix, bool envWorks)
{
    int ymd;
    if (!versionDate(version_, ymd))
        return Plan("stop", 1, "The CLI version could not be read.", false);
    if (policy.boundaries.length == 0)
        return Plan("stop", 1, "policy.kdl has no boundaries.", false);

    auto idx = policy.covering("worker-secret", version_);
    if (idx < 0)
    {
        auto first = policy.firstSince("worker-secret");
        return Plan("stop", 10,
                "This CLI build is older than the first boundary (" ~ first
                ~ "). The newer procedure does not apply.", false);
    }

    auto b = policy.boundaries[idx];
    if (secretPrefix == "unread")
        return Plan("stop", 1, "The desktop secret store could not be read.", false);

    if (b.status == "suspended")
    {
        if (envWorks)
            return Plan("keep", 0,
                    "Recovery stays suspended from " ~ b.since
                    ~ ". The saved key still signs the CLI in.", false);
        return Plan("stop", 10,
                "Recovery is suspended from " ~ b.since
                ~ ". The command will not try a new recovery.", false);
    }

    if (secretPrefix == "missing")
    {
        if (envWorks)
            return Plan("keep", 0,
                    "No desktop worker secret was found. The saved key still signs the CLI in.", false);
        return Plan("stop", 1,
                "Sign in to the Cursor desktop app, then run cursor-session-sync again.", false);
    }

    if (secretPrefix == b.secretPrefix)
    {
        if (envWorks)
            return Plan("use", 0,
                    "This build is inside the boundary that starts at " ~ b.since ~ ".", false);
        return Plan("recover", 0,
                "This build is inside the boundary that starts at " ~ b.since ~ ".", false);
    }

    auto changed = suspendFrom(policy, version_, secretPrefix, "expected " ~ b.secretPrefix);
    auto msg = "The desktop secret prefix differs from this boundary. Recovery is suspended for "
        ~ version_ ~ ".";
    if (envWorks)
        msg ~= " The saved key was left in place.";
    return Plan("stop", 10, msg, changed);
}

unittest
{
    enum seed = q{
catalog "cursor-session-sync-policy" version="1" {
  boundary "worker-secret" {
    since "2026.08.11-e8db854"
    os "windows"
    secret-prefix "v10"
    status "active"
    holds "The desktop worker secret is a personal API key."
  }
  boundary "user-env" {
    since "2026.08.11-e8db854"
    os "windows"
    status "active"
    holds "A CURSOR_API_KEY in the user environment signs the CLI in."
  }
}
};
    auto mid = parsePolicy(seed);
    auto plan = decide(mid, "2026.09.15-abcd", "v10", true);
    assert(plan.action == "use" && !plan.changed);
    assert(mid.boundaries.length == 2);

    auto early = parsePolicy(seed);
    auto old = decide(early, "2026.07.01-abcd", "v10", false);
    assert(old.code == 10 && !old.changed);
    assert(early.boundaries.length == 2);

    auto split = parsePolicy(seed);
    auto changed = decide(split, "2026.12.20-ffff", "other", true);
    assert(changed.code == 10 && changed.changed);
    assert(split.boundaries.length == 3);
    assert(split.boundaries[0].until == "2026.12.20-ffff");
    assert(split.boundaries[2].status == "suspended");
    assert(split.boundaries[2].since == "2026.12.20-ffff");

    auto still = decide(split, "2026.11.01-abcd", "v10", true);
    assert(still.action == "use" && !still.changed);
    assert(split.boundaries.length == 3);

    auto again = decide(split, "2027.01.02-abcd", "other", false);
    assert(again.code == 10 && !again.changed);
    assert(split.boundaries.length == 3);

    auto same = parsePolicy(seed);
    auto day = decide(same, "2026.08.11-e8db854", "other", false);
    assert(day.changed);
    assert(same.boundaries.length == 2);
    assert(same.boundaries[0].status == "suspended");
    assert(same.boundaries[0].until.length == 0);
    assert(same.boundaries[1].name == "user-env");
    assert(same.boundaries[1].status == "active");

    auto text = serializePolicy(parsePolicy(seed));
    assert(text.indexOf("until") < 0);
    assert(text.indexOf("secret-prefix") > 0);
}
