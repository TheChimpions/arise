# Homebrew formula for arise. This repository is its own tap:
#
#   brew tap thechimpions/arise https://github.com/TheChimpions/arise
#   brew install arise
#
# url and sha256 name the tarball the Release workflow built from a signed tag.
# After each release, copy the SHA-256 from that release's SHA256SUMS here.
class Arise < Formula
  desc "Set up and manage a Solana validator on a remote server over SSH"
  homepage "https://github.com/TheChimpions/arise"
  url "https://github.com/TheChimpions/arise/releases/download/v1.1.0/arise-1.1.0.tar.gz"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"
  license "Apache-2.0"
  head "https://github.com/TheChimpions/arise.git", branch: "main"

  def install
    libexec.install "system.sh", "arise.sh", "ascend.sh", "exchange.sh", "reawaken.sh",
                    "lib", "VERSION", "hexis.env.example"
    # The scripts are not on PATH themselves: `arise` is system.sh, the one entry
    # point. Credentials saved at a prompt go under ~/.config, not into the Cellar,
    # where an upgrade would remove them.
    (bin/"arise").write_env_script libexec/"system.sh",
      ARISE_CMD:      "arise",
      HEXIS_ENV_FILE: "${HEXIS_ENV_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/arise/hexis.env}"
    doc.install "README.md", "SECURITY.md", "LICENSE", "NOTICE", "docs"
  end

  test do
    assert_match "Usage:", shell_output("#{bin}/arise -h")
    assert_match version.to_s, shell_output("#{bin}/arise --version")
  end
end
