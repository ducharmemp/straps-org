{
  description = "straps-org — Org files in Neovim, drawn as straps, for you and the agents of straps.nvim";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  inputs.neovim-nightly-overlay.url = "github:nix-community/neovim-nightly-overlay";

  outputs = { self, nixpkgs, ... }@inputs:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
      nightlyPackages = system: inputs.neovim-nightly-overlay.inputs.nixpkgs.legacyPackages.${system}.extend (_: _: {
        neovim-unwrapped = inputs.neovim-nightly-overlay.packages.${system}.default;
      });

      mkPlugin = pkgs: pkgs.vimUtils.buildVimPlugin {
        pname = "straps-org";
        version = self.shortRev or self.dirtyShortRev or "dev";
        src = self;
        nvimSkipModules = [ "straps-org.search_process" "straps-org.pandoc_filter" ];
        meta.description = "Org files in Neovim, drawn as straps, for you and the agents of straps.nvim";
        meta.license = pkgs.lib.licenses.mit;
      };

      mkExportPrograms = pkgs: [
        pkgs.pandoc
        (pkgs.texliveSmall.withPackages (ps: [ ps.wrapfig ps.ulem ps.jknapltx ]))
      ];

      suitesWithStraps = [ "agents" "approval" "checks" "paths" "plan" "plan_random" "run_blocks" "save" "save_random" "save_sequence" "schedule" "schedule_run" "schedule_system" "sessions" "setup" "share" "share_model" "tools" "tutorial_agents" ];
      suitesWithTimes = [ "speed" ];
    in
    {
      packages = forAllSystems (pkgs: rec {
        straps-org = mkPlugin pkgs;
        default = straps-org;
      });

      overlays.default = final: prev: {
        vimPlugins = prev.vimPlugins // { straps-org = mkPlugin final; };
      };

      nixvimModules = let
        org = { lib, config, pkgs, ... }:
          let cfg = config.plugins."straps-org";
          in {
            options.plugins."straps-org" = {
              enable = lib.mkEnableOption "straps-org";
              package = lib.mkOption {
                type = lib.types.package;
                default = mkPlugin pkgs;
                defaultText = lib.literalExpression ''inputs.straps-org.packages.''${system}.default'';
                description = "The straps-org plugin package.";
              };
              settings = lib.mkOption {
                type = lib.types.attrsOf lib.types.anything;
                default = { };
                example = { files = [ "~/org" ]; notes = "~/org/notes.org"; };
                description = "Options for setup(). Write a function with lib.generators.mkLuaInline.";
              };
              exportPrograms = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = "Add pandoc and pdflatex to the PATH of Neovim, for exports.";
              };
            };
            config = lib.mkIf cfg.enable {
              extraPlugins = [ cfg.package ];
              extraPackages = lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.libnotify
                ++ lib.optionals cfg.exportPrograms (mkExportPrograms pkgs);
              extraConfigLua = lib.mkAfter ''
                require('straps-org').setup(${lib.generators.toLua { } cfg.settings})
              '';
            };
          };
      in {
        "straps-org" = org;
        default = org;
      };

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell { packages = [ pkgs.neovim pkgs.poppler-utils ] ++ mkExportPrograms pkgs; };
      });

      checks = nixpkgs.lib.genAttrs systems (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          mkTests = pkgs: pkgs.stdenvNoCC.mkDerivation {
            name = "straps-org-tests";
            src = self;
            nativeBuildInputs = [ pkgs.neovim ];
            dontBuild = true;
            doCheck = true;
            checkPhase = ''
              export HOME=$TMPDIR/home
              export XDG_DATA_HOME=$TMPDIR/data XDG_STATE_HOME=$TMPDIR/state XDG_CACHE_HOME=$TMPDIR/cache
              export TZDIR=${pkgs.tzdata}/share/zoneinfo
              export XDG_CONFIG_HOME=$TMPDIR/config XDG_RUNTIME_DIR=$TMPDIR/runtime
              mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
              chmod 700 "$XDG_RUNTIME_DIR"
              skip=" ${toString (suitesWithStraps ++ suitesWithTimes)} "
              fail=0
              for suite in $(grep -o 'or { .* }$' tests/run.lua | grep -o '"[a-z_]*"' | tr -d '"'); do
                case "$skip" in *" $suite "*) continue ;; esac
                echo "== $suite"
                timeout 300 nvim --headless -u NONE -l tests/run.lua "$suite" || fail=1
              done
              [ "$fail" = 0 ]
            '';
            installPhase = "touch $out";
          };
        in
        {
          nixvim-module = (import ./tests/nixvim-module.nix {
            inherit pkgs;
            modules = self.nixvimModules;
            package = mkPlugin pkgs;
            exportPrograms = mkExportPrograms pkgs;
          }).check;
          tests = mkTests pkgs;
        }
        // nixpkgs.lib.optionalAttrs (inputs.neovim-nightly-overlay.packages ? ${system}) {
          tests-nightly = mkTests (nightlyPackages system);
        });
    };
}
