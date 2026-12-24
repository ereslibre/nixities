{
  description = "nixities";

  nixConfig = {
    extra-substituters = ["https://blood-nix.cachix.org"];
    extra-trusted-public-keys = ["blood-nix.cachix.org-1:Rn5z1w6gncVJEeeT/Ym9s8AWbNj0b3lVwe9UP3d5tgI="];
  };

  inputs = {
    # Keeps its own nixpkgs so that the blood-nix binary cache hits.
    blood-nix.url = "github:polyvariant/blood-nix";
    flake-utils.url = "github:numtide/flake-utils";
    homelab.url = "github:ereslibre/homelab";
    llm-agents.follows = "homelab/llm-agents";
    microvm = {
      url = "github:astro/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixpkgs.follows = "homelab/nixpkgs";
  };

  outputs = {
    self,
    blood-nix,
    flake-utils,
    llm-agents,
    microvm,
    nixpkgs,
    ...
  }:
    flake-utils.lib.eachDefaultSystem (system: let
      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };
      pkgs-cuda = import nixpkgs {
        inherit system;
        config = {
          allowUnfree = true;
          cudaSupport = true;
        };
      };
      wasmRuntimes = with pkgs; [wasmtime wavm];
      wasmGenericTools = with pkgs; [binaryen wabt wasm-tools];
      devGenericTools = with pkgs; [lldb pkg-config];
      allWasmTools = wasmGenericTools ++ wasmRuntimes ++ devGenericTools;
    in {
      packages =
        # blood-nix does not support every default system.
        nixpkgs.lib.optionalAttrs (blood-nix.packages ? ${system}) {
          inherit (blood-nix.packages.${system}) blood;
        }
        // {
          cuda.ollama = pkgs-cuda.callPackage ./packages/ollama {};
          wasi-sdk-19 = pkgs.callPackage ./packages/wasi-sdk-19 {};
          wasi-sdk-20 = pkgs.callPackage ./packages/wasi-sdk-20 {};
          vms =
            nixpkgs.lib.mapAttrs
            (name: nixosDefinition: nixosDefinition.config.microvm.declaredRunner)
            self.outputs.nixosConfigurations.${system}.vms;
        };
      # Exposes all of nixpkgs (`nix run .#<package>`) and llm-agents.nix
      # (`nix run .#llm-agents.<package>`).
      legacyPackages =
        pkgs
        // {
          llm-agents = llm-agents.packages.${system};
        };
      devShells = {
        default = self.devShells.${system}.nix;
        languages = {
          generic = pkgs.callPackage ./shells/languages/generic {inherit devGenericTools;};
        };
        nix = pkgs.mkShell {buildInputs = with pkgs; [alejandra just];};
        wasi-sdk-19 = pkgs.callPackage ./shells/wasi-sdk {
          inherit allWasmTools;
          wasi-sdk = self.packages.${system}.wasi-sdk-19;
        };
        wasi-sdk-20 = pkgs.callPackage ./shells/wasi-sdk {
          inherit allWasmTools;
          wasi-sdk = self.packages.${system}.wasi-sdk-20;
        };
        wasm = pkgs.callPackage ./shells/wasm {inherit allWasmTools;};
        upstream = {
          containerd-wasm-shims = pkgs.callPackage ./shells/upstream/containerd-wasm-shims {};
          elm = pkgs.callPackage ./shells/upstream/elm {};
          ghc = pkgs.callPackage ./shells/upstream/ghc {};
          grace = pkgs.callPackage ./shells/upstream/grace {};
          libkrun = pkgs.callPackage ./shells/upstream/libkrun {};
          rustc = pkgs.callPackage ./shells/upstream/rustc {inherit devGenericTools;};
          servo = pkgs.callPackage ./shells/upstream/servo {inherit devGenericTools;};
          wasi-libc =
            pkgs.callPackage ./shells/upstream/wasi-libc {inherit allWasmTools;};
          wasi-vfs-19 = pkgs.callPackage ./shells/upstream/wasi-vfs {
            inherit allWasmTools;
            wasi-sdk = self.packages.${system}.wasi-sdk-19;
          };
          wasi-vfs-20 = pkgs.callPackage ./shells/upstream/wasi-vfs {
            inherit allWasmTools;
            wasi-sdk = self.packages.${system}.wasi-sdk-20;
          };
          zig = pkgs.callPackage ./shells/upstream/zig {};
        };
      };
      nixosConfigurations.vms = {
        generic-dev = nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            microvm.nixosModules.microvm
            {
              microvm = {
                interfaces = [
                  {
                    type = "user";
                    id = "microvm-test";
                    mac = "02:00:00:00:00:01";
                  }
                ];
                hypervisor = "qemu";
              };
              systemd.services.run-script-at-init = {
                description = "A minimal example for a custom systemd service";
                wantedBy = ["multi-user.target"];
                # serviceConfig = {
                #   ExecStart = "/some/path";
                #   User = "root";
                #   Group = "root";
                # };
                script = ''
                  touch /root/hello-world
                '';
              };
              networking.hostName = "nixity-vm";
              nix.settings.experimental-features = ["nix-command" "flakes"];
              environment = {
                shellInit = ''
                  clear
                  ${pkgs.bat}/bin/bat --decorations=never --language=markdown <<EOF
                  # Welcome to your NixOS-based VM!

                    - User: $(whoami)
                  EOF
                '';
                systemPackages = devGenericTools;
              };
              services.getty.autologinUser = "root";
              system.stateVersion = "23.05";
            }
          ];
        };
        emulated-dev = nixpkgs.lib.nixosSystem {
          inherit system;
          modules = let
            pkgs = import nixpkgs {
              inherit system;
              crossSystem.config = "aarch64-unknown-linux-gnu";
            };
          in [
            {nixpkgs.crossSystem.config = "aarch64-unknown-linux-gnu";}
            microvm.nixosModules.microvm
            {
              microvm = {
                cpu = "cortex-a72";
                vcpu = 128;
                mem = 131072;
                shares = [];
                writableStoreOverlay = "/nix/.rw-store";
                volumes = [
                  {
                    image = "nix-store-overlay.img";
                    mountPoint = "/nix/.rw-store";
                    size = 262144;
                  }
                ];
                interfaces = [
                  {
                    type = "user";
                    id = "microvm-test";
                    mac = "02:00:00:00:00:01";
                  }
                ];
                hypervisor = "qemu";
              };
              systemd.services.run-script-at-init = {
                description = "A minimal example for a custom systemd service";
                wantedBy = ["multi-user.target"];
                # serviceConfig = {
                #   ExecStart = "/some/path";
                #   User = "root";
                #   Group = "root";
                # };
                script = ''
                  touch /root/hello-world
                '';
              };
              networking.hostName = "nixity-vm";
              nix.settings.experimental-features = ["nix-command" "flakes"];
              environment = {
                shellInit = ''
                  clear
                  ${pkgs.bat}/bin/bat --decorations=never --language=markdown <<EOF
                  # Welcome to your NixOS-based VM!

                    - User: $(whoami)
                  EOF
                '';
                systemPackages = with pkgs; [git];
              };
              services.getty.autologinUser = "root";
              system.stateVersion = "23.05";
            }
          ];
        };
      };
    })
    // {
      templates = rec {
        go = {
          path = ./devenv/templates/go;
          description = "Go project";
        };
        haskell = {
          path = ./devenv/templates/haskell;
          description = "Haskell project";
        };
        python = {
          path = ./devenv/templates/python;
          description = "Python project";
        };
        rust = {
          path = ./devenv/templates/rust;
          description = "Rust project";
        };
        webapp = {
          path = ./devenv/templates/webapp;
          description = "Web app project";
        };
      };
    }
    // {
      # Used by helpers such as ,,,
      inherit nixpkgs;
    };
}
