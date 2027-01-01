class Drip < Formula
  desc "Coordinate people and agents through a work graph and event log"
  homepage "https://github.com/escherize/drip"
  url "https://github.com/escherize/drip/releases/download/v@VERSION@/drip-v@VERSION@-linux-x86_64.tar.gz"
  sha256 "@LINUX_X86_64@"
  license "MIT"

  # Every platform needs some url, or Homebrew cannot load the formula far
  # enough to report the unsupported architecture.
  on_macos do
    on_arm do
      url "https://github.com/escherize/drip/releases/download/v@VERSION@/drip-v@VERSION@-darwin-arm64.tar.gz"
      sha256 "@DARWIN_ARM64@"
    end
    depends_on arch: :arm64
  end

  on_linux do
    depends_on arch: :x86_64
  end

  def install
    bin.install "drip"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/drip --version")
  end
end
