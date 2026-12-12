-- MP3Joiner DMG Creation Script
-- Vytvoří profesionální DMG s pozadím a ikonami.
-- Cesty berou PROJECT_DIR z prostředí, jinak aktuální složku skriptu.

on projectRoot()
    set envRoot to do shell script "printf %s \"${PROJECT_DIR:-}\""
    if envRoot is not "" then return envRoot
    set envRoot to do shell script "pwd"
    return envRoot
end projectRoot

tell application "Finder"
    set rootPath to my projectRoot()
    set tempFolder to (path to desktop as string) & "MP3Joiner_DMG"
    do shell script "mkdir -p " & quoted form of POSIX path of tempFolder

    -- Očekávaná Release build cesta relativně k PROJECT_DIR / DerivedData přes BUILD_APP
    set appPath to do shell script "printf %s \"${BUILD_APP:-}\""
    if appPath is "" then
        set appPath to rootPath & "/build/Build/Products/Release/MP3Joiner.app"
    end if
    do shell script "test -d " & quoted form of appPath
    do shell script "cp -R " & quoted form of appPath & " " & quoted form of POSIX path of tempFolder

    do shell script "ln -s /Applications " & quoted form of POSIX path of tempFolder & "/Applications"

    set iconSize to 128
    set appPosition to {100, 100}
    set appsPosition to {300, 100}

    set dmgWindow to make new Finder window
    set target of dmgWindow to folder tempFolder
    set bounds of dmgWindow to {100, 100, 600, 400}
    set current view of dmgWindow to icon view
    set icon size of icon view options of dmgWindow to iconSize
    set position of item "MP3Joiner.app" of dmgWindow to appPosition
    set position of item "Applications" of dmgWindow to appsPosition
    close dmgWindow

    set dmgPath to rootPath & "/MP3Joiner-1.0.0-professional.dmg"
    do shell script "hdiutil create -volname \"MP3Joiner\" -srcfolder " & quoted form of POSIX path of tempFolder & " -ov -format UDZO " & quoted form of dmgPath

    -- Identita podpisu z CODE_SIGN_IDENTITY (bez hardcoded home cesty)
    set signIdentity to do shell script "printf %s \"${CODE_SIGN_IDENTITY:-Developer ID Application}\""
    do shell script "codesign --force --sign " & quoted form of signIdentity & " " & quoted form of dmgPath

    do shell script "rm -rf " & quoted form of POSIX path of tempFolder
    display dialog "DMG soubor byl úspěšně vytvořen: " & dmgPath
end tell
