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
    # Optional: environment variables of this context only, for its login
    # shells and for the agents and terminals its Orca server starts.
    env = {
      # Vitest starts about one worker per core. Runs of several agents
      # overlap here, and two of them were enough to fill the machine's CPU.
      # This sets the workers of each run (Vitest 4 and later) and wins over
      # the project's own setting, so a project that runs its test files one
      # at a time gets 2 as well: see docs/configuration.md.
      VITEST_MAX_WORKERS = "2";
    };
    # Optional: how many vitest runs of this context may go at once; the others
    # wait for their turn (nix/vitest-queue/). Without it there is no queue.
    vitestSlots = 2;
  };
}
