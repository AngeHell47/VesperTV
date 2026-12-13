import 'package:cached_network_image/cached_network_image.dart';
// `file`'s own `FileSystem` isn't used here — just `File`/`LocalFileSystem`
// — and it collides with flutter_cache_manager's identically-named
// abstract class below, which is the one actually being implemented.
import 'package:file/file.dart' hide FileSystem;
import 'package:file/local.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path/path.dart' as p;
import 'image_diagnostics.dart';
import 'package:path_provider/path_provider.dart';

/// `CachedNetworkImage`'s own default cache manager splits its cache
/// across two different kinds of storage in a way that quietly breaks on
/// Android: the cache *index* (which URL maps to which file, and whether
/// it's still fresh) lives under `getApplicationSupportDirectory()` — a
/// location the OS never touches on its own — but the actual cached
/// image *files* live under `getTemporaryDirectory()`, which on Android
/// is `context.cacheDir`: storage the OS is explicitly documented to
/// reclaim under its own judgment, independent of anything the app does,
/// and does so more aggressively the less free storage a device has.
///
/// Confirmed directly on a real box: posters already fetched and shown
/// once still had to be re-downloaded from scratch after nothing more
/// than an ordinary force-stop/relaunch — no uninstall, no manual cache
/// clear. The index still said "cached"; the actual file the OS had
/// already reclaimed simply wasn't there anymore, so every poster paid
/// its full first-load network cost again on every cold start, not just
/// the first one ever.
///
/// Fix: point the cache's files at the *same* kind of storage its own
/// index already correctly uses, so both live or die together instead of
/// silently drifting out of sync. Installed once in main.dart, before
/// `runApp`, as [CachedNetworkImageProvider.defaultCacheManager] — every
/// `CachedNetworkImage` in the app already goes through that static
/// field whenever it isn't given a `cacheManager:` of its own, so no
/// individual call site needs to change.
///
/// Limits: the package default (200 files / 30 days) evicted a big
/// catalog's posters almost as fast as they were browsed, so every scroll
/// back re-downloaded them. 1500 files (~100-250 MB with HD posters at
/// w342 and a few w1280 backdrops — fine even on an 8 GB Fire Stick) and
/// 60 days; TMDB's terms cap caching their images at 6 months, so the
/// stale period must stay under ~180 days.
final CacheManager persistentImageCacheManager =
    CacheManager(_posterCacheConfig);

final Config _posterCacheConfig = Config('noxplayer_posters',
    fileService: DiagnosticImageFileService(),
    stalePeriod: const Duration(days: 60),
    maxNrOfCacheObjects: 1500,
    fileSystem: _PersistentFileSystem('noxplayer_posters'));

/// One `SELECT 1` on the posters' cache index (Send log's `dbWait posters=`):
/// flutter_cache_manager keeps it in sqflite on Android / iPhone / Apple TV /
/// Mac, with one read (and a write) per picture it hands out. False when it
/// isn't open yet or isn't a database (Windows / Linux: a JSON file).
Future<bool> pingPosterCache() async {
  final repo = _posterCacheConfig.repo;
  if (repo is! CacheObjectProvider) return false;
  final db = repo.db;
  if (db == null || !db.isOpen) return false;
  await db.rawQuery('SELECT 1');
  return true;
}

/// A cache of its own on the same storage as the posters (its own folder
/// and file count), e.g. V-Musik's covers: they no longer push the posters
/// out of [persistentImageCacheManager]'s 1500 files (or the other way
/// round), and V-Musik settings can say how much they take and clear them
/// ([persistentCacheBytes]).
CacheManager persistentCacheManager(String key,
        {required int maxFiles, required Duration stale}) =>
    CacheManager(Config(key,
        stalePeriod: stale,
        maxNrOfCacheObjects: maxFiles,
        fileSystem: _PersistentFileSystem(key)));

/// What a [persistentCacheManager]'s folder holds, in bytes.
Future<int> persistentCacheBytes(String key) async {
  final String base;
  try {
    base = (await getApplicationSupportDirectory()).path;
  } catch (_) {
    return 0;
  }
  final directory = const LocalFileSystem().directory(p.join(base, key));
  if (!await directory.exists()) return 0;
  var total = 0;
  await for (final entry
      in directory.list(recursive: true, followLinks: false)) {
    if (entry is File) {
      try {
        total += await entry.length();
      } catch (_) {
        // Removed while counting.
      }
    }
  }
  return total;
}

/// Identical to `flutter_cache_manager`'s own default `IOFileSystem`,
/// except rooted at [getApplicationSupportDirectory] instead of
/// [getTemporaryDirectory] — see this file's doc comment for why that's
/// the one thing that actually needed to change.
class _PersistentFileSystem implements FileSystem {
  _PersistentFileSystem(this._cacheKey)
      : _fileDir = _createDirectory(_cacheKey) {
    // A folder that can't be made (no path plugin in tests) fails each file
    // the cache asks for; never as an error nobody listened to.
    _fileDir.ignore();
  }

  final String _cacheKey;
  final Future<Directory> _fileDir;

  static Future<Directory> _createDirectory(String key) async {
    final baseDir = await getApplicationSupportDirectory();
    final path = p.join(baseDir.path, key);
    const fs = LocalFileSystem();
    final directory = fs.directory(path);
    await directory.create(recursive: true);
    return directory;
  }

  @override
  Future<File> createFile(String name) async {
    final directory = await _fileDir;
    if (!(await directory.exists())) {
      await _createDirectory(_cacheKey);
    }
    return directory.childFile(name);
  }
}
