cask "loadvian" do
  version "1.0.0"
  sha256 "d8fbf6fac9505e00757a8d04b56541ad34d65a770b4cce3468fb5ccdc64cda31"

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
