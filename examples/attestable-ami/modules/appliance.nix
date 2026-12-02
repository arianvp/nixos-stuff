# A sealed appliance: no shell, no logins, nothing that survives a reboot.
# There is nothing to log in to, so no operator can reach what it runs.
{ modulesPath, ... }:
{
  imports = [
    "${modulesPath}/profiles/image-based-appliance.nix"
    "${modulesPath}/profiles/bashless.nix"
  ];

  boot.loader.grub.enable = false;

  users.allowNoPasswordLogin = true;

  # Nobody logs in to edit files, raise privileges or render text.
  programs.nano.enable = false;
  security.sudo.enable = false;
  fonts.fontconfig.enable = false;

  # EC2 describes its hardware with ACPI, and the UKI boots without a device
  # tree.
  hardware.deviceTree.enable = false;

  fileSystems."/" = {
    fsType = "tmpfs";
    options = [ "mode=0755" ];
  };
}
