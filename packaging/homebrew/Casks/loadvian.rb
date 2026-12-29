cask "loadvian" do
  version "1.6.0"
  sha256 "e2b37ce9521b1af8b5182cdc0c755d6ec8a6741c477f02810f2c29c0af86d6f8"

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
