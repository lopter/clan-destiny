{ config, lib, pkgs, self, ... }:
let
  inherit (self.inputs.destiny-config.lib) usergroups;

  cfg = config.clan-destiny.syncthing;
in
{
  options.clan-destiny.syncthing.createUserAccounts = with lib; mkOption {
    type = with types; listOf (enum (builtins.attrNames usergroups.familyUsers));
    description = ''
      Create Syncthing credentials using vars for each listed user. This is
      useful on its own to generate credentials for use in home-manager.
    '';
    default = [ ];
  };

  config = lib.mkIf (builtins.length cfg.createUserAccounts > 0) {
    clan.core.vars.generators =
    let
      mkUserVarGenerator = userName: {
        files = {
          cert = { owner = userName; group = userName; };
          # Has to be owned by root since non-secret files are placed
          # in the nix store (and it will be world readable anyway).
          deviceId = { secret = false; };
          key = { owner = userName; group = userName; };
          apiKey = { owner = userName; group = userName; };
        };
        runtimeInputs = with pkgs; [
          coreutils
          gawk
          gnugrep
          syncthing
        ];
        script = ''
          trim() {
            awk '{ gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print }'
          }

          export TMPDIR=/tmp
          TEMPORARY=$(mktemp -d)
          syncthing generate --config $out --data "$TEMPORARY"
          mv $out/key.pem $out/key
          mv $out/cert.pem $out/cert
          grep -oP '(?<=<device id=")[^"]+' $out/config.xml | uniq | trim > $out/deviceId
          grep -oP '<apikey>\K[^<]+' $out/config.xml | uniq | trim > $out/apiKey
          rm $out/config.xml
        '';
      };
      mkGeneratorName = userName: "clan-destiny-syncthing-account-${userName}";
      mkPair = userName: lib.nameValuePair (mkGeneratorName userName) (mkUserVarGenerator userName);
    in
      builtins.listToAttrs (map mkPair cfg.createUserAccounts);
  };
}
