{ pkgs, modules, package, exportPrograms }:
let
  lib = pkgs.lib;
  evaluate = evaluateWith pkgs;
  systemWith = isLinux: pkgs // { stdenv = pkgs.stdenv // { hostPlatform = pkgs.stdenv.hostPlatform // { inherit isLinux; }; }; };
  onLinux = evaluateWith (systemWith true) modules.default { plugins."straps-org".enable = true; };
  onMac = evaluateWith (systemWith false) modules.default { plugins."straps-org".enable = true; };
  evaluateWith = pkgs: module: config: (lib.evalModules {
    specialArgs = { inherit pkgs; };
    modules = [
      {
        options.extraPlugins = lib.mkOption { type = lib.types.listOf lib.types.package; default = [ ]; };
        options.extraPackages = lib.mkOption { type = lib.types.listOf lib.types.package; default = [ ]; };
        options.extraConfigLua = lib.mkOption { type = lib.types.lines; default = ""; };
      }
      module
      config
    ];
  }).config;
  disabled = evaluate modules.default { };
  enabled = evaluate modules.default { plugins."straps-org".enable = true; };
  named = evaluate modules."straps-org" { plugins."straps-org".enable = true; };
  custom = evaluate modules.default {
    plugins."straps-org" = {
      enable = true;
      package = pkgs.emptyDirectory;
      exportPrograms = true;
      settings = { files = [ "~/org" ]; agenda.span = "day"; capture.t.template = lib.generators.mkLuaInline "function() return '* A' end"; };
    };
  };
  ordered = evaluate modules.default {
    plugins."straps-org".enable = true;
    extraConfigLua = "require('straps').setup({})";
  };
  registration = "require('straps-org').setup({})\n";
  notifyPrograms = lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.libnotify;
  predicates = {
    disabledPackages = disabled.extraPlugins == [ ] && disabled.extraPackages == [ ];
    disabledLua = disabled.extraConfigLua == "";
    defaultPackage = map toString enabled.extraPlugins == [ (toString package) ];
    linuxPrograms = map toString onLinux.extraPackages == [ (toString pkgs.libnotify) ];
    macPrograms = onMac.extraPackages == [ ];
    enabledLua = enabled.extraConfigLua == registration;
    customPackage = map toString custom.extraPlugins == [ (toString pkgs.emptyDirectory) ];
    customPrograms = map toString custom.extraPackages == map toString (notifyPrograms ++ exportPrograms);
    aliasPackages = map toString named.extraPlugins == map toString enabled.extraPlugins;
    aliasLua = named.extraConfigLua == enabled.extraConfigLua;
    registrationOrder = ordered.extraConfigLua == "require('straps').setup({})\n${registration}";
  };
  settings = pkgs.writeText "settings.lua" ''
    package.preload["straps-org"] = function()
      return { setup = function(options) given = options end }
    end
    ${custom.extraConfigLua}
    assert(vim.deep_equal(given.files, { "~/org" }))
    assert(given.agenda.span == "day")
    assert(given.capture.t.template() == "* A")
  '';
in {
  inherit predicates;
  check = assert lib.all (value: value) (builtins.attrValues predicates);
    pkgs.runCommand "straps-org-nixvim-module-contract" { nativeBuildInputs = [ pkgs.neovim-unwrapped ]; } ''
      HOME=$TMPDIR nvim --headless -u NONE -i NONE -l ${settings}
      touch $out
    '';
}
