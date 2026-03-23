{
  description = "SMAppService wrapper for nix-darwin — proper app icons in macOS Login Items";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs = { self, nixpkgs }:
    let
      forAllSystems = fn:
        nixpkgs.lib.genAttrs [ "aarch64-darwin" "x86_64-darwin" ] (system:
          fn nixpkgs.legacyPackages.${system}
        );

      defaultIcon = ./resources/nix-snowflake-colors.icns;

      # Serialize a Nix value to plist XML fragment (dict entries only).
      # Handles: bool, int, string, list, attrset.
      toPlistEntries = value:
        let
          lib = nixpkgs.lib;
          serialize = v:
            if builtins.isBool v then
              (if v then "<true/>" else "<false/>")
            else if builtins.isInt v then
              "<integer>${toString v}</integer>"
            else if builtins.isString v then
              "<string>${v}</string>"
            else if builtins.isList v then
              "<array>\n${lib.concatMapStringsSep "\n" serialize v}\n</array>"
            else if builtins.isAttrs v then
              "<dict>\n${lib.concatStringsSep "\n" (lib.mapAttrsToList (k: val:
                "<key>${k}</key>\n${serialize val}"
              ) v)}\n</dict>"
            else throw "toPlistEntries: unsupported type";
          mkEntry = k: v: "<key>${k}</key>\n${serialize v}";
        in
        lib.concatStringsSep "\n" (lib.mapAttrsToList mkEntry value);
    in
    {
      lib.mkServiceApp =
        pkgs:
        {
          bundleIdentifier,
          bundleName,
          icon ? defaultIcon,
          services, # attrset: { "com.foo.agent" = { command = "exec ..."; waitForPath = null; extraPlistKeys = {}; }; }
        }:
        let
          lib = nixpkgs.lib;
          serviceNames = builtins.attrNames services;

          # Resolve icon: .app path → extract .icns, .icns path → use directly
          resolvedIcon =
            let iconStr = toString icon;
            in
            if lib.hasSuffix ".app" iconStr then
              pkgs.runCommand "extracted-icon" {} ''
                PLIST="${icon}/Contents/Info.plist"
                ICON_NAME=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIconFile" "$PLIST" 2>/dev/null || true)
                if [ -z "$ICON_NAME" ]; then
                  ICON_NAME=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIconName" "$PLIST" 2>/dev/null || true)
                fi
                if [ -z "$ICON_NAME" ]; then
                  echo "darwin-smapp: no icon found in ${iconStr}, using fallback" >&2
                  cp ${defaultIcon} $out
                  exit 0
                fi
                # Append .icns if no extension
                case "$ICON_NAME" in
                  *.icns) ;;
                  *) ICON_NAME="$ICON_NAME.icns" ;;
                esac
                ICON_PATH="${icon}/Contents/Resources/$ICON_NAME"
                if [ -f "$ICON_PATH" ]; then
                  cp "$ICON_PATH" $out
                else
                  echo "darwin-smapp: icon file $ICON_PATH not found, using fallback" >&2
                  cp ${defaultIcon} $out
                fi
              ''
            else
              icon;

          mkWrapperSrc = name: command: waitForPath:
            pkgs.writeText "wrapper-${name}.c" (''
              #include <unistd.h>
            '' + lib.optionalString (waitForPath != null) ''
              #include <stdio.h>
              #define WAIT_PATH ${builtins.toJSON waitForPath}
              #define POLL_US   500000  /* 500 ms */
              #define TIMEOUT_S 60
            '' + ''
              int main() {
            '' + lib.optionalString (waitForPath != null) ''
                for (int i = 0; i < TIMEOUT_S * 1000000 / POLL_US; i++) {
                  if (access(WAIT_PATH, X_OK) == 0) break;
                  if (i == 0)
                    fprintf(stderr, "darwin-smapp: waiting for %s ...\n", WAIT_PATH);
                  usleep(POLL_US);
                }
            '' + ''
                char *argv[] = {"/bin/sh", "-c", ${builtins.toJSON command}, NULL};
                execv("/bin/sh", argv);
                return 1;
              }
            '');

          mkServicePlist = name:
            let
              cfg = services.${name};
              extraKeys = cfg.extraPlistKeys or {};
              extraXml = lib.optionalString (extraKeys != {}) (toPlistEntries extraKeys);
            in
            pkgs.writeText "${name}.plist" ''
              <?xml version="1.0" encoding="UTF-8"?>
              <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
              <plist version="1.0">
              <dict>
                  <key>Label</key>
                  <string>${name}</string>
                  <key>BundleProgram</key>
                  <string>Contents/MacOS/${name}</string>
                  <key>RunAtLoad</key>
                  <true/>
                  <key>AssociatedBundleIdentifiers</key>
                  <array>
                      <string>${bundleIdentifier}</string>
                  </array>
                  ${extraXml}
              </dict>
              </plist>
            '';

          infoPlist = pkgs.writeText "Info.plist" ''
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>CFBundleIdentifier</key>
                <string>${bundleIdentifier}</string>
                <key>CFBundleName</key>
                <string>${bundleName}</string>
                <key>CFBundleDisplayName</key>
                <string>${bundleName}</string>
                <key>CFBundleExecutable</key>
                <string>register</string>
                <key>CFBundleIconFile</key>
                <string>AppIcon</string>
                <key>CFBundlePackageType</key>
                <string>APPL</string>
                <key>CFBundleVersion</key>
                <string>1.0</string>
                <key>LSUIElement</key>
                <true/>
            </dict>
            </plist>
          '';

          appName = bundleName;
        in
        pkgs.stdenv.mkDerivation {
          name = "smapp-${lib.replaceStrings [" "] ["-"] appName}";
          src = ./src;

          buildInputs = [ pkgs.apple-sdk_15 ];

          buildPhase =
            let
              serviceCommands = builtins.concatStringsSep "\n" (map (name:
                let
                  cfg = services.${name};
                  wrapperSrc = mkWrapperSrc name cfg.command (cfg.waitForPath or null);
                in ''
                  $CC -o "$BUNDLE/Contents/MacOS/${name}" ${wrapperSrc}
                  cp ${mkServicePlist name} "$BUNDLE/Contents/Library/LaunchAgents/${name}.plist"
                ''
              ) serviceNames);
            in ''
              runHook preBuild

              BUNDLE="$out/${appName}.app"
              mkdir -p "$BUNDLE/Contents/MacOS"
              mkdir -p "$BUNDLE/Contents/Resources"
              mkdir -p "$BUNDLE/Contents/Library/LaunchAgents"

              cp ${infoPlist} "$BUNDLE/Contents/Info.plist"
              cp ${resolvedIcon} "$BUNDLE/Contents/Resources/AppIcon.icns"

              $CC -framework Foundation -framework ServiceManagement \
                -o "$BUNDLE/Contents/MacOS/register" \
                register.m

              ${serviceCommands}

              /usr/bin/codesign --force --sign - --deep "$BUNDLE"

              runHook postBuild
            '';

          installPhase = "true";
        };

      darwinModules.default = { config, lib, pkgs, ... }:
        let
          cfg = config.services.darwin-smapp;

          bundleSubmodule = lib.types.submodule {
            options = {
              bundleIdentifier = lib.mkOption {
                type = lib.types.str;
                description = "CFBundleIdentifier for the .app bundle.";
              };

              bundleName = lib.mkOption {
                type = lib.types.str;
                description = "Display name shown in System Settings > Login Items.";
              };

              icon = lib.mkOption {
                type = lib.types.path;
                default = defaultIcon;
                description = ''
                  Path to .icns icon file or .app bundle (icon is extracted automatically).
                  Defaults to the Nix snowflake icon.
                '';
              };

              services = lib.mkOption {
                type = lib.types.attrsOf (lib.types.submodule {
                  options.command = lib.mkOption {
                    type = lib.types.str;
                    description = "Shell command to execute for this service.";
                  };
                  options.waitForPath = lib.mkOption {
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                    description = ''
                      Wait for this path to become executable before running the command.
                      Useful when the executable lives on a volume that may not be mounted
                      at login time (e.g. /nix on macOS APFS). Times out after 60 seconds.
                    '';
                  };
                  options.extraPlistKeys = lib.mkOption {
                    type = lib.types.attrsOf lib.types.anything;
                    default = {};
                    description = "Extra keys merged into the service LaunchAgent plist (e.g. KeepAlive, ThrottleInterval).";
                  };
                });
                default = {};
                description = "Services to register as LaunchAgents under this bundle.";
              };
            };
          };

          builtBundles = lib.mapAttrs (_name: bundleCfg:
            let
              bundle = self.lib.mkServiceApp pkgs {
                inherit (bundleCfg) bundleIdentifier bundleName icon services;
              };
              appName = bundleCfg.bundleName;
            in {
              inherit bundle appName;
              path = "/Applications/Nix Apps/${appName}.app";
            }
          ) cfg.bundles;

          bundleNames = builtins.attrNames cfg.bundles;
        in
        {
          options.services.darwin-smapp = {
            enable = lib.mkEnableOption "SMAppService wrapper for proper app icons in macOS Login Items";

            bundles = lib.mkOption {
              type = lib.types.attrsOf bundleSubmodule;
              default = {};
              description = "App bundles to create. Each bundle groups related services under one icon in System Settings.";
            };
          };

          config = lib.mkMerge [
            # Always unregister — must run even when module is disabled to clean up
            {
              system.activationScripts.preActivation.text = ''
                # Unregister all existing smapp bundles before reconfiguration
                # Must run as console user — root cannot unregister user-scoped SMAppService agents
                consoleUser="$(/usr/bin/stat -f '%Su' /dev/console)"
                for app in "/Applications/Nix Apps/"*.app; do
                  reg="$app/Contents/MacOS/register"
                  if [ -x "$reg" ]; then
                    echo "darwin-smapp: unregistering $(basename "$app")..."
                    sudo -u "$consoleUser" "$reg" --unregister 2>/dev/null || true
                  fi
                done
              '';
            }

            (lib.mkIf cfg.enable {
              system.activationScripts.postActivation.text =
                let
                  expectedApps = lib.concatStringsSep " " (map (name:
                    let b = builtBundles.${name}; in
                    ''"${b.appName}.app"''
                  ) bundleNames);

                  installCommands = lib.concatStringsSep "\n" (map (name:
                    let b = builtBundles.${name}; in ''
                      echo "darwin-smapp: installing ${b.appName}..."
                      rm -rf "${b.path}"
                      cp -RL "${b.bundle}/${b.appName}.app" "${b.path}"
                    ''
                  ) bundleNames);

                  registerCommands = lib.concatStringsSep "\n" (map (name:
                    let b = builtBundles.${name}; in ''
                      sudo -u "$consoleUser" open -W "${b.path}"
                    ''
                  ) bundleNames);
                in ''
                  # Remove stale smapp bundles not in current config
                  expected=(${expectedApps})
                  for app in "/Applications/Nix Apps/"*.app; do
                    [ -e "$app" ] || continue
                    reg="$app/Contents/MacOS/register"
                    [ -x "$reg" ] || continue
                    name="$(basename "$app")"
                    found=0
                    for e in "''${expected[@]}"; do
                      [ "$name" = "$e" ] && found=1 && break
                    done
                    if [ "$found" = "0" ]; then
                      echo "darwin-smapp: removing stale $name..."
                      rm -rf "$app"
                    fi
                  done

                  ${installCommands}

                  echo "darwin-smapp: registering services..."
                  consoleUser="$(/usr/bin/stat -f '%Su' /dev/console)"
                  ${registerCommands}
                '';
            })
          ];
        };

      packages = forAllSystems (pkgs: {
        default = self.lib.mkServiceApp pkgs {
          bundleIdentifier = "org.nixos.darwin-smapp-example";
          bundleName = "darwin-smapp-example";
          services = {
            "org.nixos.smapp.test-service" = {
              command = "exec /bin/sleep 86400";
            };
          };
        };
      });
    };
}
