# One context = one Linux user + one Orca server + one primary harness.
# uid is fixed so that the user's resource slice (user-<uid>.slice) can be
# named at build time; it matches what NixOS gave the users before.
{
  personal = {
    primary = "claude"; # Opus 5.5 / Fable 5.1
    orcaPort = 6768;
    uid = 1000;
  };
  work = {
    primary = "claude"; # Opus 5.5 / Fable 5.1
    orcaPort = 6769;
    uid = 1001;
  };
}
