# darwin-smapp

**Proper app icons for nix-darwin services in macOS Login Items**

nix-darwin LaunchAgents appear as generic "sh" entries labeled "Item from unidentified developer" in **System Settings > General > Login Items & Extensions**. darwin-smapp wraps them in `.app` bundles using Apple's [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice) API so they display with a proper icon and name — even with ad-hoc code signing.

## Requirements

- macOS 13+ (Ventura) — SMAppService API
- nix-darwin
- Active GUI session (registration via `open` requires a logged-in user)

## Usage

### As a flake dependency

```nix
# flake.nix
inputs.darwin-smapp = {
  url = "github:not-in-stock/darwin-smapp";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

### Library: `lib.mkServiceApp`

Build a `.app` bundle with embedded LaunchAgent plists:

```nix
darwin-smapp.lib.mkServiceApp pkgs {
  bundleIdentifier = "com.example.my-service";
  bundleName = "My Service";

  # Icon: path to .icns, path to .app (extracted automatically), or omit for Nix snowflake
  # icon = ./my-icon.icns;

  services = {
    "com.example.my-agent" = {
      command = "exec ${myPackage}/bin/my-service --flag";
      # Optional: extra LaunchAgent plist keys
      extraPlistKeys = {
        KeepAlive = true;
        ThrottleInterval = 3;
      };
    };
  };
};
```

**Icon resolution:**
- `.icns` file → used directly
- `.app` bundle path → icon extracted from `Info.plist → CFBundleIconFile`
- Omitted → Nix snowflake icon (built-in)

### nix-darwin module

```nix
# In your nix-darwin configuration
modules = [
  inputs.darwin-smapp.darwinModules.default
];
```

```nix
services.darwin-smapp = {
  enable = true;
  bundles = {
    # One bundle per app (own icon)
    kanata-bar = {
      bundleIdentifier = "com.kanata-bar";
      bundleName = "Kanata Bar";
      icon = "${kanata-bar-app}/Applications/Kanata Bar.app";
      services."com.kanata-bar.agent".command = "exec ${kanata-bar}/bin/kanata-bar";
    };

    # Group multiple services under one bundle
    nix-services = {
      bundleIdentifier = "org.nixos.services";
      bundleName = "nix-darwin";
      services = {
        "org.nixos.smapp.skhd".command = "exec ${skhd}/bin/skhd";
        "org.nixos.smapp.borders".command = "exec ${borders}/bin/borders";
      };
    };
  };
};
```

## How it works

1. A Nix derivation builds a synthetic `.app` bundle containing:
   - **Compiled C wrappers** per service (`execv("/bin/sh", "-c", command)` — shell scripts can't be codesigned)
   - **Embedded LaunchAgent plists** with `AssociatedBundleIdentifiers`
   - **Objective-C register binary** that calls `SMAppService.agent().register()`
   - **App icon** (`.icns`)

2. During `darwin-rebuild switch`:
   - **preActivation**: unregisters all existing smapp bundles
   - **postActivation**: copies new bundles into `/Applications/Nix Apps/`, runs `open -W` to trigger registration

3. macOS displays the bundle icon and name in Login Items for all registered services.

## Limitations

- **Agents only** — SMAppService daemons require manual user approval with full SIP enabled, which breaks declarative configuration. Use legacy `launchd.daemons` for system-level services.
- **Service identifier conflicts** — cannot register an agent whose identifier matches an existing legacy LaunchAgent. Use a different namespace (e.g. `org.nixos.smapp.skhd` instead of `org.nixos.skhd`).
- **BTM UI lag** — after `darwin-rebuild switch`, System Settings may take a moment to update. Service toggles may appear stale until the next reboot, though services are functional immediately.
- **GUI session required** — `open -W` delegates to the logged-in user's session via Mach IPC. Works from SSH if a user is logged in graphically. Fails on headless systems with no GUI session.
- **`.app` suffix** — macOS always shows the `.app` extension in System Settings (e.g. "Kanata Bar.app").
