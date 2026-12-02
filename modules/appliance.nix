# A sealed appliance: no shell, no logins, nothing that survives a reboot.
# There is nothing to log in to, so no operator can reach what it runs.
#
# The root is a tmpfs, so the Nix store has to come from somewhere else, such
# as a read-only partition of the image.
{ modulesPath, ... }:
{
  imports = [
    "${modulesPath}/profiles/image-based-appliance.nix"
    "${modulesPath}/profiles/bashless.nix"
  ];

  # No getty asks for a login, and no user needs a password to log in with.
  services.getty.enable = false;
  users.allowNoPasswordLogin = true;

  # Nobody logs in to edit files, raise privileges or render text.
  programs.nano.enable = false;
  security.sudo.enable = false;
  fonts.fontconfig.enable = false;

  fileSystems."/" = {
    fsType = "tmpfs";
    options = [ "mode=0755" ];
  };
}
