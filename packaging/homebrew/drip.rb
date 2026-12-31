class Drip < Formula
  desc "Coordinate people and agents through a work graph and event log"
  homepage "https://github.com/escherize/drip"
  version "@VERSION@"
  license "MIT"

  on_macos do
    depends_on arch: :arm
    url "https://github.com/escherize/drip/releases/download/v#{version}/drip-v#{version}-darwin-arm64.tar.gz"
    sha256 "@DARWIN_ARM64@"
  end

  on_linux do
    depends_on arch: :x86_64
    url "https://github.com/escherize/drip/releases/download/v#{version}/drip-v#{version}-linux-x86_64.tar.gz"
    sha256 "@LINUX_X86_64@"
  end

  def install
    bin.install "drip"
  end

  test do
    system bin/"drip", "--version"
  end
end
