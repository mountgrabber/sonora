# Builds this fork against the sibling sonora-core checkout (input `sonora-core`): the two
# trees are merged into one source with vendor/sonora-core and path dependencies.
{ inputs, ... }:
{
  perSystem =
    {
      system,
      lib,
      ...
    }:
    let
      root = ../.;

      pkgs = import inputs.nixpkgs {
        inherit system;
        overlays = [ (import inputs.rust-overlay) ];
      };

      toolchainChannel = (lib.importTOML (root + "/rust-toolchain.toml")).toolchain.channel;
      cargoVersion = (lib.importTOML (root + "/Cargo.toml")).workspace.package.version;

      # The sonora fork plus the sonora-core fork, rewritten to path dependencies. Only the
      # files cargo and the app installer read are copied, so docs edits do not rebuild deps.
      src = pkgs.runCommand "sonora-yandex-source" { } ''
        mkdir -p $out/vendor/sonora-core
        for item in .cargo Cargo.toml Cargo.lock crates assets COPYING scripts rust-toolchain.toml; do
          if [ -e "${root}/$item" ]; then
            cp -R "${root}/$item" "$out/"
          fi
        done
        cp -R "${inputs.sonora-core}/Cargo.toml" "${inputs.sonora-core}/crates" "$out/vendor/sonora-core/"
        if [ -d "${inputs.sonora-core}/vendor" ]; then
          cp -R "${inputs.sonora-core}/vendor" "$out/vendor/sonora-core/"
        fi
        chmod -R u+w "$out"
        ${pkgs.python3}/bin/python3 ${./merge-core.py} "$out"
      '';

      rustToolchain = pkgs.rust-bin.stable.${toolchainChannel}.minimal;
      craneLib = (inputs.crane.mkLib pkgs).overrideToolchain (_: rustToolchain);

      runtimeLibraries =
        with pkgs;
        if pkgs.stdenv.hostPlatform.isLinux then
          [
            vulkan-loader
            wayland
            libxkbcommon
            libxcb
            libx11
            libxcursor
            libxi
            fontconfig
            freetype
            alsa-lib
            dbus
            webkitgtk_4_1
            glib-networking
          ]
        else
          [ ];

      gstPluginPath = lib.makeSearchPathOutput "lib" "lib/gstreamer-1.0" (
        with pkgs.gst_all_1;
        [
          gstreamer
          gst-plugins-base
          gst-plugins-good
        ]
      );

      gsettingsSchemas = lib.concatMapStringsSep ":" (
        package: "${package}/share/gsettings-schemas/${package.name}"
      ) (
        with pkgs;
        [
          gsettings-desktop-schemas
          gtk3
        ]
      );

      alsaPluginDirectory = pkgs.symlinkJoin {
        name = "sonora-alsa-plugins";
        paths = [
          "${pkgs.pipewire}/lib/alsa-lib"
          "${pkgs.alsa-plugins}/lib/alsa-lib"
        ];
      };

      soloistRuntime = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        SONORA_SOLOIST_LAUNCHER = pkgs.writeShellScript "sonora-soloist" ''
          if [[ $HOME && ! -v PIPEWIRE_CONFIG_DIR && ! -v PIPEWIRE_CONFIG_PREFIX && ! -v PIPEWIRE_CONFIG_NAME ]]; then
            for config in "''${XDG_CONFIG_HOME:-$HOME/.config}"/pipewire/{client.conf,client.conf.d/*.conf} \
              "$HOME"/.config/pipewire/{client.conf,client.conf.d/*.conf} \
              /{etc,usr/share}/pipewire/{client.conf,client.conf.d/*.conf}; do
              [[ -r $config ]] && break
            done
            [[ -r $config ]] || export PIPEWIRE_CONFIG_DIR=${pkgs.pipewire}/share/pipewire
          fi
          exec ${pkgs.stdenv.cc.bintools.dynamicLinker} \
            --library-path ${
              lib.makeLibraryPath [
                pkgs.stdenv.cc.cc.lib
                pkgs.pipewire
                pkgs.libpulseaudio
              ]
            } "$@"
        '';
      };

      linuxFixup = lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
        patchelf \
          --set-interpreter "${pkgs.stdenv.cc.bintools.dynamicLinker}" \
          --add-rpath "${lib.makeLibraryPath (runtimeLibraries ++ [ pkgs.stdenv.cc.cc.lib ])}" \
          "$out/bin/sonora"
        wrapProgram "$out/bin/sonora" \
          --set ALSA_PLUGIN_DIR ${alsaPluginDirectory} \
          --prefix GIO_EXTRA_MODULES : ${pkgs.glib-networking}/lib/gio/modules \
          --prefix GST_PLUGIN_SYSTEM_PATH_1_0 : ${gstPluginPath} \
          --prefix XDG_DATA_DIRS : ${gsettingsSchemas}
      '';

      cargoVendorDir = craneLib.vendorCargoDeps { inherit src; };

      commonArgs = {
        inherit src;
        inherit cargoVendorDir;
        pname = "sonora";
        version = cargoVersion;
        strictDeps = true;
        doCheck = false;
        # The Nix Apple SDK has no Metal compiler, so on macOS gpui compiles its shaders at
        # launch instead of reaching for Xcode at build time.
        cargoExtraArgs =
          "--locked --package sonora"
          + lib.optionalString pkgs.stdenv.hostPlatform.isDarwin " --features runtime-shaders";

        nativeBuildInputs = with pkgs; [
          cmake
          pkg-config
        ];

        buildInputs =
          with pkgs;
          lib.flatten [
            (lib.optionals stdenv.hostPlatform.isLinux [
              dbus
              fontconfig
              libxcb
              libxkbcommon
              libx11
              pipewire
              stdenv.cc.cc.lib
              (alsa-lib-with-plugins.override {
                plugins = [
                  alsa-plugins
                  pipewire
                ];
              })
            ])
            (lib.optionals stdenv.hostPlatform.isDarwin [
              apple-sdk_15
              (darwinMinVersionHook "10.15")
            ])
          ];
      };

      cargoArtifacts = craneLib.buildDepsOnly (
        commonArgs
        // {
          buildPhaseCargoCommand = "cargoWithProfile build ${commonArgs.cargoExtraArgs}";
        }
      );

      sonora = craneLib.buildPackage (
        commonArgs
        // {
          inherit cargoArtifacts;
          nativeBuildInputs = commonArgs.nativeBuildInputs ++ [ pkgs.installShellFiles ];
          env = soloistRuntime;

          installPhase = ''
            runHook preInstall

            install -Dm755 target/release/sonora "$out/bin/sonora"
            ${
              if pkgs.stdenv.hostPlatform.isDarwin then
                ''
                  install -Dm755 target/release/sonora "$out/Applications/Sonora.app/Contents/MacOS/sonora"
                  install -Dm444 "$src/assets/macos/sonora.icns" \
                    "$out/Applications/Sonora.app/Contents/Resources/sonora.icns"
                  install -Dm444 "$src/assets/macos/Assets.car" \
                    "$out/Applications/Sonora.app/Contents/Resources/Assets.car"

                  sed \
                    "s/@VERSION@/$version/g" \
                    "$src/assets/macos/Info.plist" \
                    > "$out/Applications/Sonora.app/Contents/Info.plist"

                  LICENSE_DIR="$out/Applications/Sonora.app/Contents/Resources"
                ''
              else
                ''
                  install -Dm444 "$src/assets/linux/sonora.desktop" \
                    "$out/share/applications/sonora.desktop"
                  install -Dm444 "$src/assets/linux/sonora.svg" \
                    "$out/share/icons/hicolor/scalable/apps/sonora.svg"
                  for icon in "$src"/assets/linux/icons/hicolor/*/apps/sonora.png; do
                    size="$(basename "$(dirname "$(dirname "$icon")")")"
                    install -Dm444 "$icon" \
                      "$out/share/icons/hicolor/$size/apps/sonora.png"
                  done

                  LICENSE_DIR="$out/share/licenses/sonora"
                ''
            }
            # scripts/install-licenses.sh reads docs/THIRD-PARTY.md from its own tree; the
            # merged source leaves docs out, so give it a tree with the notices in place
            # without changing src (which would invalidate the cached dependency build).
            licenseTree="$(mktemp -d)"
            cp -a "$src/." "$licenseTree/"
            chmod -R u+w "$licenseTree"
            mkdir -p "$licenseTree/docs"
            install -m 444 "${root}/docs/THIRD-PARTY.md" "$licenseTree/docs/THIRD-PARTY.md"
            bash "$licenseTree/scripts/install-licenses.sh" "$LICENSE_DIR"

            ${lib.optionalString (pkgs.stdenv.buildPlatform.canExecute pkgs.stdenv.hostPlatform) ''
              installShellCompletion --cmd sonora \
                --bash <("$out/bin/sonora" completions bash) \
                --zsh <("$out/bin/sonora" completions zsh) \
                --fish <("$out/bin/sonora" completions fish)
            ''}
            runHook postInstall
          '';

          postFixup = linuxFixup;

          meta = {
            description = "A native, familiar music streaming client — Yandex Music fork";
            mainProgram = "sonora";
            license = with lib.licenses; [
              gpl3Plus
              ofl
              isc
            ];
            platforms = lib.platforms.linux ++ lib.platforms.darwin;
          };
        }
      );

      # Apple's own xcrun, so `xcrun metal` can reach the Metal toolchain that Xcode 26 mounts
      # outside DEVELOPER_DIR (the devshell note from upstream).
      xcodeXcrun = pkgs.runCommandLocal "xcode-xcrun" { } ''
        mkdir -p $out/bin
        ln -s /usr/bin/xcrun $out/bin/xcrun
      '';
    in
    {
      packages = {
        inherit sonora;
        default = sonora;
        # The merged source tree, handy for inspecting the lock rewrite.
        source = src;
      };

      apps.default = {
        type = "app";
        program = "${sonora}/bin/sonora";
      };

      devShells.default = pkgs.mkShell {
        nativeBuildInputs = with pkgs; [
          pkg-config
          cmake
          python3
          rustToolchain
          sccache
        ];

        buildInputs = runtimeLibraries;

        env = soloistRuntime;

        LD_LIBRARY_PATH = lib.makeLibraryPath runtimeLibraries;

        ALSA_PLUGIN_DIR =
          if pkgs.stdenv.hostPlatform.isLinux then
            "${pkgs.symlinkJoin {
              name = "alsa-plugins-combined";
              paths = [
                "${pkgs.alsa-plugins}/lib/alsa-lib"
                "${pkgs.pipewire}/lib/alsa-lib"
              ];
            }}"
          else
            "";

        shellHook =
          pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
            if [ ! -d /run/opengl-driver ]; then
              export VK_DRIVER_FILES="${pkgs.mesa}/share/vulkan/icd.d"
              export VK_IMPLICIT_LAYER_PATH="${pkgs.mesa}/share/vulkan/implicit_layer.d"
              export __EGL_VENDOR_LIBRARY_DIRS="${pkgs.mesa}/share/glvnd/egl_vendor.d"
              export LIBGL_DRIVERS_PATH="${pkgs.mesa}/lib/dri"
              export GBM_BACKENDS_PATH="${pkgs.mesa}/lib/gbm"
            fi
            export GIO_EXTRA_MODULES="${pkgs.glib-networking}/lib/gio/modules''${GIO_EXTRA_MODULES:+:$GIO_EXTRA_MODULES}"
            export GST_PLUGIN_SYSTEM_PATH_1_0="${
              pkgs.lib.makeSearchPathOutput "lib" "lib/gstreamer-1.0" (
                with pkgs.gst_all_1;
                [
                  gstreamer
                  gst-plugins-base
                  gst-plugins-good
                ]
              )
            }''${GST_PLUGIN_SYSTEM_PATH_1_0:+:$GST_PLUGIN_SYSTEM_PATH_1_0}"
          ''
          + lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
            if xcode="$(env -u DEVELOPER_DIR /usr/bin/xcode-select -p 2>/dev/null)"; then
              export DEVELOPER_DIR="$xcode"
              export PATH="${xcodeXcrun}/bin:$PATH"
              export CXXFLAGS="''${CXXFLAGS:-} -isysroot $SDKROOT"
            fi
          ''
          + ''
            echo "Sonora (Yandex fork) devshell: nix build .# builds the app; cargo test -p yandex runs the provider tests."
          '';
      };

      formatter = pkgs.nixfmt;
    };
}
