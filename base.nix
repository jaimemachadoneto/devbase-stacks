{
  pkgs,
  lib,
  config,
  ...
}:
let
  cfg = config.base;

  # Every verb always exists, even with nothing wired up for the project's
  # stack, so `check` or `run` is never a "command not found" surprise.
  mkTask = verb: cmds: {
    exec =
      if cmds == [ ] then
        ''
          printf '\033[2mnothing wired up for `%s` in this project\033[0m\n' ${lib.escapeShellArg verb}
        ''
      else
        ''
          set -eu
          ${lib.concatMapStringsSep "\n" (c: ''
            printf '\033[1;34m▸\033[0m %s\n' ${lib.escapeShellArg c}
            ${c}
          '') cmds}
        '';
  };

  # colbymchenry/codegraph (MIT): a code graph of the project in SQLite, for
  # the context pack of deliver (decision 12 of the development workflow).
  # The release bundle holds the JavaScript, its node_modules and one native
  # addon; nixpkgs' Node runs it, so only the addon needs a patch on Linux.
  # Telemetry is always off (decision 12a).
  codegraphVersion = "1.6.7";
  codegraphSrcs = {
    aarch64-darwin = {
      name = "darwin-arm64";
      hash = "sha256-du0INexgXufDVCMlwzrzWOU/dduSgOrh7qZjb2L3VC4=";
    };
    x86_64-darwin = {
      name = "darwin-x64";
      hash = "sha256-eUjf6kp01jv7aMcACR3onb03LnbEe6nOVv7LAhr6Qw4=";
    };
    aarch64-linux = {
      name = "linux-arm64";
      hash = "sha256-vBYoocGu1Y2wiXb8v38pfJoWa2oRLAnKCMWIVJxOTew=";
    };
    x86_64-linux = {
      name = "linux-x64";
      hash = "sha256-VZEL74BTmXxf/QIk6H1lQ6SY8K16wyBFj7M99mIhehY=";
    };
  };
  codegraphSrc =
    codegraphSrcs.${pkgs.stdenv.hostPlatform.system}
      or (throw "base.codegraph: no codegraph release for ${pkgs.stdenv.hostPlatform.system}");
  codegraph = pkgs.stdenv.mkDerivation {
    pname = "codegraph";
    version = codegraphVersion;
    src = pkgs.fetchurl {
      url = "https://github.com/colbymchenry/codegraph/releases/download/v${codegraphVersion}/codegraph-${codegraphSrc.name}.tar.gz";
      inherit (codegraphSrc) hash;
    };
    nativeBuildInputs = [
      pkgs.makeWrapper
    ]
    ++ lib.optional pkgs.stdenv.isLinux pkgs.autoPatchelfHook;
    buildInputs = lib.optional pkgs.stdenv.isLinux pkgs.stdenv.cc.cc.lib;
    dontStrip = true;
    installPhase = ''
      runHook preInstall
      mkdir -p $out/lib/codegraph
      cp -R lib/. $out/lib/codegraph/
      # The flags of the launcher of the bundle, with nixpkgs' Node.
      makeWrapper ${pkgs.nodejs_22}/bin/node $out/bin/codegraph \
        --add-flags "--liftoff-only --disable-warning=ExperimentalWarning --max-semi-space-size=16" \
        --add-flags "$out/lib/codegraph/dist/bin/codegraph.js" \
        --set CODEGRAPH_TELEMETRY 0 \
        --set DO_NOT_TRACK 1
      runHook postInstall
    '';
    meta.license = lib.licenses.mit;
  };

  taskOption =
    verb: description:
    lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      inherit description;
      example = [ "echo hello" ];
    };
in
{
  options.base = {
    # The five verbs every project answers are declared so they always exist and
    # carry docs. Any other name a project sets (`base.commands.deploy`) becomes
    # a command of the same name, so a per-repo verb needs no change here.
    commands = lib.mkOption {
      default = { };
      description = "Shell commands per verb. Each attribute becomes a script of the same name.";
      type = lib.types.submodule {
        freeformType = lib.types.attrsOf (lib.types.listOf lib.types.str);
        options = {
          fmt = taskOption "fmt" "Shell commands run by `fmt`: format all code in place.";
          lint = taskOption "lint" "Shell commands run by `lint`: static analysis and type checks.";
          check = taskOption "check" "Shell commands run by `check`: the test suite. Named `check` rather than `test` because `test` is a POSIX shell builtin and would shadow the script.";
          build = taskOption "build" "Shell commands run by `build`: produce build artifacts.";
          run = taskOption "run" "Shell commands run by `run`: start the application.";
          deploy = taskOption "deploy" "Shell commands run by `deploy`. Set `base.release.enable` to make it start a release; a project with its own pipeline leaves it empty.";
        };
      };
    };

    stacks = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Language stacks active in this project. Each language module appends its own name; used by the shell banner and `base list`.";
    };

    # `deploy` on a project that CI releases: it tags the release branch and
    # pushes the tag, and the GitHub workflows build and publish. Projects with
    # a pipeline of their own (GitLab at work) leave this off.
    release = {
      enable = lib.mkEnableOption "`deploy` as a release: `deploy patch|minor|major` tags the release branch as vX.Y.Z and pushes the tag";
      branch = lib.mkOption {
        type = lib.types.str;
        default = "main";
        description = "The only branch `deploy` releases from.";
      };
    };

    # The edit checks of the agent harness plugins (`base hook`) read this.
    tddGuard = lib.mkOption {
      type = lib.types.enum [
        "off"
        "warn"
        "block"
      ];
      default = "warn";
      description = "The TDD guard for agent edits: `warn` reminds the agent when production code changes with no test file changed, `block` refuses the edit, `off` does nothing.";
    };

    # Verbs that run before each commit, whatever made the change: a person,
    # Claude Code, OpenCode. The shell writes .git/hooks/pre-commit for them.
    preCommit = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "lint" ];
      description = "Commands (usually verbs such as `lint`) that `git commit` runs first. A failure stops the commit. Empty means no hook.";
    };

    # The steps that make the test suite runnable: install the dependencies of
    # the project. `devenv test` runs them before `check`, so CI needs no
    # separate install step.
    testSetup = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "uv sync --extra dev" ];
      description = "Commands that `devenv test` runs before `check`, to install the dependencies of the project. Empty means the suite needs no setup.";
    };

    # Python is a tool here, not a stack: agents and one-off scripts reach for
    # it to do work in projects written in something else entirely. Turn it off
    # in a project that must prove it needs nothing but its own toolchain.
    # The code graph is optional, and off by default (decision 12). It is
    # never set up with `codegraph install`, which edits the files of the
    # agents (decision 12b).
    codegraph.enable = lib.mkEnableOption "the code graph of colbymchenry/codegraph: the binary, telemetry off, and `codegraph init` one time, so deliver/pack.py adds the impact of a work item";

    scriptingPython =
      lib.mkEnableOption "a bare CPython interpreter for ad-hoc scripting, in projects of any language"
      // {
        default = true;
      };
  };

  config = {
    # Only when the python stack is absent: that module owns the interpreter,
    # and a second python3 in the same profile would collide with its venv.
    # macOS ships a /usr/bin/python3 that is an Xcode stub and only errors, so
    # without this there is no working interpreter in a non-python project.
    # Nothing is installed into it — libraries mean the python stack and a
    # pyproject.toml, not `pip install`.
    # gh lets `deploy` follow the CI run it started.
    packages =
      lib.optional (cfg.scriptingPython && !config.languages.python.enable) pkgs.python3
      ++ lib.optional cfg.release.enable pkgs.gh
      ++ lib.optional cfg.codegraph.enable codegraph;

    # The release script sits beside this module, so a published copy of the
    # module carries it too.
    base.commands.deploy = lib.mkIf cfg.release.enable [
      ''BASE_RELEASE_BRANCH=${lib.escapeShellArg cfg.release.branch} ${pkgs.bash}/bin/bash ${./release.sh} "$@"''
    ];

    # Language modules append to base.commands, so a project mixing Go and Node
    # gets both languages' work from one `check`.
    scripts = lib.mapAttrs mkTask cfg.commands // {
      # CI runs `setup`, then `check` and `lint` in the same shell. The venv of
      # `devenv test` differs from the venv of `devenv shell`, so one setup
      # cannot serve both.
      setup = mkTask "setup" cfg.testSetup;
    };

    # `devenv test` is what CI runs: the same setup and the same suite.
    enterTest = lib.mkIf (cfg.commands.check != [ ]) ''
      set -eu
      ${lib.concatMapStringsSep "\n" (c: c) cfg.testSetup}
      check
    '';

    env = {
      BASE_STACKS = lib.concatStringsSep "," cfg.stacks;
      BASE_TDD_GUARD = cfg.tddGuard;
      BASE_PRE_COMMIT = lib.concatStringsSep "\n" cfg.preCommit;
    }
    // lib.optionalAttrs cfg.codegraph.enable {
      # pack.py reads it to know that the code graph is on (decision 12d).
      BASE_CODEGRAPH = "1";
      CODEGRAPH_TELEMETRY = "0";
      DO_NOT_TRACK = "1";
    };

    enterShell = ''
      ${lib.optionalString cfg.codegraph.enable ''
        # One time: build the index. .codegraph/ stays out of git, also with no
        # line in the .gitignore of the project.
        if [ ! -d "$DEVENV_ROOT/.codegraph" ] && git -C "$DEVENV_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
          exclude="$(git -C "$DEVENV_ROOT" rev-parse --git-path info/exclude)"
          case "$exclude" in /*) ;; *) exclude="$DEVENV_ROOT/$exclude" ;; esac
          mkdir -p "$(dirname "$exclude")"
          grep -qxF '/.codegraph/' "$exclude" 2>/dev/null || printf '/.codegraph/\n' >>"$exclude"
          printf '\033[2mcodegraph: building the index one time\033[0m\n'
          codegraph init --yes --local-only "$DEVENV_ROOT" >"$DEVENV_ROOT/.devenv/codegraph-init.log" 2>&1 ||
            printf '\033[33mcodegraph init failed: see .devenv/codegraph-init.log\033[0m\n'
        fi
      ''}
      if [ -n "''${BASE_STACKS:-}" ]; then
        printf '\033[2m%s\033[0m \033[2m·\033[0m \033[2m%s\033[0m\n' \
          "''${DEVENV_ROOT##*/}" "$BASE_STACKS"
      fi
    '';
  };
}
