# One context = one Linux user + one Orca server, running Claude Code.
# uid is fixed so that the user's resource slice (user-<uid>.slice) can be
# named at build time; it matches what NixOS gave the users before.
{
  personal = {
    orcaPort = 6768;
    uid = 1000;
  };
  work = {
    orcaPort = 6769;
    uid = 1001;
  };
}
