cask "loadvian" do
  version "1.4.0"
  sha256 "c8ec1614b163bd3257c85c68523e29e7a349644cff4715c8eaa641f14817907a"

  url "https://github.com/onemsoft/loadvian/releases/download/v#{version}/Loadvian-#{version}.dmg"
  name "Loadvian"
  desc "Resource manager for AI-powered development"
  homepage "https://loadvian.com/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "Loadvian.app"
  binary "#{appdir}/Loadvian.app/Contents/Helpers/loadvian"

  uninstall quit: "com.onemsoft.labs.loadvian"

  zap trash: [
    "~/Library/Application Support/Loadvian",
    "~/Library/Preferences/com.onemsoft.labs.loadvian.plist",
  ]
end
