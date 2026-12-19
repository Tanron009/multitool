import SwiftUI

// If the App Importer asked to open an imported app, this process turns into that app right here, before any
// Multitool screen exists. Otherwise Multitool starts as usual.
RSLauncherRunGuestIfRequested(CommandLine.argc, CommandLine.unsafeArgv)
RecipeShareApp.main()
