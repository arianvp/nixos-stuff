pkgs:
let
  pkgs' = pkgs.extend (pkgs.lib.composeManyExtensions (import ../overlays));
in
{
  inherit (pkgs')
    spire-controller-manager
    spire-credentialcomposer-x509
    kube-jwt-signer-openbao
    kube-kms-openbao
    spire-tpm-plugin
    spire
    he-ddns
    jj-gh-stack
    git-meta
    otelcol
    aws-agent-skills
    iam-policy-autopilot
    ;
}
