/// Version of this build. Raise it with every new build, keeping it equal to the
/// installer version (windows/installer/mindsync.iss) and the pubspec version.
/// Then set the same number as MINDSYNC_APP_LATEST_<PLATFORM> on the server, so
/// installed copies show the update notice in Settings.
const String kAppVersion = '1.0.1';
