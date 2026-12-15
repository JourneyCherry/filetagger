/// 폴더 수정 시각을 **"직속 구성이 그대로다"의 근거로 믿어도 되는지** 판정한다.
///
/// 스캐너는 수정 시각이 지난번과 같은 불투명 폴더를 다시 나열하지 않고 저장된 관측을
/// 쓴다. 그 생략이 옳으려면 파일 시스템이 직속 항목의 생성·삭제·이름 변경마다 폴더의
/// 수정 시각을 **곧바로** 갱신해야 하는데, 이것은 파일 시스템과 접근 경로마다 다르다:
/// - Windows NTFS는 그렇게 한다(로컬 볼륨에서 감시 핸들이 열린 폴더까지 확인했다).
///   FAT·exFAT는 Windows가 폴더 시각을 갱신하는지 문서로 확인되지 않고 쓰기 시각의
///   해상도도 거칠다. 네트워크 드라이브는 클라이언트가 속성을 캐시해 잠시 옛 값을 준다.
/// - Linux는 POSIX가 부모 폴더의 수정 시각 갱신을 요구하고 로컬 파일 시스템이 그대로
///   따른다. 네트워크 파일 시스템(NFS·SMB)은 속성 캐시로 옛 값을 줄 수 있고, FUSE는
///   구현마다 달라 가릴 수 없다.
///
/// 그래서 **확인된 것만 믿고 나머지는 늘 나열한다**(지금까지의 동작). 잘못 믿으면 바뀐
/// 폴더를 놓쳐 파일 수·썸네일·이동 시그니처가 옛 값에 머물고, 잘못 의심하면 느릴 뿐이다.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// 관리 폴더 하나에 대한 판정기. 스캔을 시작할 때 한 번 만들어 폴더마다 묻는다.
abstract class DirectoryTimestampTrust {
  /// 판정을 고정한다(늘 믿음/늘 의심). 실행 환경을 타지 않아야 하는 자리에서 쓴다.
  const factory DirectoryTimestampTrust.fixed(bool trusted) = _FixedTrust;

  /// [workspaceRoot]가 놓인 파일 시스템을 보고 판정기를 만든다. 알아내지 못하면
  /// 아무것도 믿지 않는다.
  ///
  /// Windows는 루트의 볼륨 하나로 정한다 — 그 아래에 다른 볼륨이 붙어 있어도 재분석
  /// 지점이라 스캐너가 따라 들어가지 않는다. Linux는 마운트가 트리 안쪽에 겹칠 수 있어
  /// 폴더마다 그 폴더를 담은 마운트를 찾는다.
  static DirectoryTimestampTrust detect(String workspaceRoot) {
    try {
      if (Platform.isWindows) {
        final volume = _windowsVolumeOf(workspaceRoot);
        return _FixedTrust(
          volume != null &&
              isTrustedWindowsVolume(
                fileSystemName: volume.fileSystemName,
                isRemote: volume.isRemote,
              ),
        );
      }
      if (Platform.isLinux) {
        final resolved = Directory(workspaceRoot).resolveSymbolicLinksSync();
        final mounts = parseMountInfo(
          File('/proc/self/mountinfo').readAsStringSync(),
        );
        return _MountTrust(p.posix.normalize(resolved), mounts);
      }
    } on Exception {
      // 판정 재료를 못 얻으면 믿지 않는 쪽으로 떨어진다(지금까지의 동작).
    }
    return const _FixedTrust(false);
  }

  /// 루트 기준 상대 경로([relativePath], '/' 구분, 루트는 빈 문자열)의 폴더 수정
  /// 시각을 믿어도 되는지.
  bool trusts(String relativePath);
}

class _FixedTrust implements DirectoryTimestampTrust {
  const _FixedTrust(this._trusted);

  final bool _trusted;

  @override
  bool trusts(String relativePath) => _trusted;
}

class _MountTrust implements DirectoryTimestampTrust {
  const _MountTrust(this._root, this._mounts);

  /// 심볼릭 링크를 풀어 낸 루트 — 마운트 정보는 실제 경로로 적혀 있다.
  final String _root;
  final List<MountEntry> _mounts;

  @override
  bool trusts(String relativePath) {
    final absolute = relativePath.isEmpty
        ? _root
        : p.posix.join(_root, relativePath);
    final mount = mountContaining(absolute, _mounts);
    return mount != null && isTrustedLinuxFileSystem(mount.fileSystemType);
  }
}

// --- 순수 판정 ---------------------------------------------------------------

/// Windows에서 폴더 수정 시각을 믿는 파일 시스템(대문자 이름). 실제로 확인한 것만
/// 담는다 — ReFS 등은 같은 규칙일 가능성이 높아도 확인하기 전까지는 넣지 않는다.
const Set<String> _trustedWindowsFileSystems = {'NTFS'};

/// Windows 볼륨을 믿어도 되는지. 네트워크 드라이브는 서버의 파일 시스템이 무엇이든
/// 클라이언트 캐시가 옛 값을 줄 수 있어 믿지 않는다.
bool isTrustedWindowsVolume({
  required String fileSystemName,
  required bool isRemote,
}) =>
    !isRemote &&
    _trustedWindowsFileSystems.contains(fileSystemName.toUpperCase());

/// Linux에서 폴더 수정 시각을 믿는 파일 시스템 유형(마운트 정보의 이름). POSIX
/// 규칙을 그대로 따르는 로컬 파일 시스템만 담는다.
const Set<String> _trustedLinuxFileSystems = {
  'ext2',
  'ext3',
  'ext4',
  'btrfs',
  'xfs',
  'f2fs',
  'zfs',
  'tmpfs',
};

/// Linux 파일 시스템 유형을 믿어도 되는지.
bool isTrustedLinuxFileSystem(String fileSystemType) =>
    _trustedLinuxFileSystems.contains(fileSystemType);

/// 마운트 하나 — 붙은 자리와 파일 시스템 유형.
class MountEntry {
  const MountEntry(this.mountPoint, this.fileSystemType);

  final String mountPoint;
  final String fileSystemType;
}

/// `/proc/self/mountinfo`의 내용에서 마운트 지점과 유형을 뽑는다. 형식이 맞지 않는
/// 줄은 건너뛴다.
///
/// 한 줄은 공백으로 갈린 필드들이고, 다섯 번째가 마운트 지점, 선택 필드들 뒤의 `-`
/// 다음이 유형이다. 경로 안의 공백 등은 8진 이스케이프로 적혀 있어 되돌린다.
List<MountEntry> parseMountInfo(String content) {
  final result = <MountEntry>[];
  for (final line in content.split('\n')) {
    final fields = line.trim().split(' ');
    final separator = fields.indexOf('-');
    if (separator < 0 || fields.length <= 4 || separator + 1 >= fields.length) {
      continue;
    }
    result.add(
      MountEntry(_unescapeMountField(fields[4]), fields[separator + 1]),
    );
  }
  return result;
}

String _unescapeMountField(String field) => field.replaceAllMapped(
  RegExp(r'\\([0-7]{3})'),
  (m) => String.fromCharCode(int.parse(m[1]!, radix: 8)),
);

/// [absolutePath]를 담은 가장 안쪽 마운트. [mounts]는 순서와 무관하다. 경계는
/// 구분자까지 본다 — 접두만 맞추면 이름이 서로의 접두인 형제가 함께 걸린다.
MountEntry? mountContaining(String absolutePath, List<MountEntry> mounts) {
  MountEntry? best;
  for (final mount in mounts) {
    final point = mount.mountPoint;
    final contains =
        point == '/' ||
        absolutePath == point ||
        absolutePath.startsWith('$point/');
    if (!contains) continue;
    if (best == null || point.length > best.mountPoint.length) best = mount;
  }
  return best;
}

// --- Windows 볼륨 조회(FFI) --------------------------------------------------

/// 경로 버퍼의 글자 수. 확장 길이 경로까지 담을 수 있는 Win32의 상한이다.
const int _pathBufferChars = 32768;

/// 파일 시스템 이름 버퍼의 글자 수. `GetVolumeInformationW` 문서가 요구하는 크기다.
const int _fileSystemNameChars = 261;

/// `GetDriveTypeW`가 네트워크 드라이브에 돌려주는 값(DRIVE_REMOTE).
const int _driveRemote = 4;

final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
final int Function(Pointer<Utf16>, Pointer<Utf16>, int) _getVolumePathNameW =
    _kernel32.lookupFunction<
      Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32),
      int Function(Pointer<Utf16>, Pointer<Utf16>, int)
    >('GetVolumePathNameW');
final int Function(
  Pointer<Utf16>,
  Pointer<Utf16>,
  int,
  Pointer<Uint32>,
  Pointer<Uint32>,
  Pointer<Uint32>,
  Pointer<Utf16>,
  int,
)
_getVolumeInformationW = _kernel32
    .lookupFunction<
      Int32 Function(
        Pointer<Utf16>,
        Pointer<Utf16>,
        Uint32,
        Pointer<Uint32>,
        Pointer<Uint32>,
        Pointer<Uint32>,
        Pointer<Utf16>,
        Uint32,
      ),
      int Function(
        Pointer<Utf16>,
        Pointer<Utf16>,
        int,
        Pointer<Uint32>,
        Pointer<Uint32>,
        Pointer<Uint32>,
        Pointer<Utf16>,
        int,
      )
    >('GetVolumeInformationW');
final int Function(Pointer<Utf16>) _getDriveTypeW = _kernel32
    .lookupFunction<
      Uint32 Function(Pointer<Utf16>),
      int Function(Pointer<Utf16>)
    >('GetDriveTypeW');

/// [path]가 놓인 볼륨의 파일 시스템 이름과 네트워크 드라이브 여부. 알아내지 못하면
/// null.
({String fileSystemName, bool isRemote})? _windowsVolumeOf(String path) {
  final pathPtr = path.toNativeUtf16();
  final volume = malloc<Uint16>(_pathBufferChars).cast<Utf16>();
  final fsName = malloc<Uint16>(_fileSystemNameChars).cast<Utf16>();
  try {
    if (_getVolumePathNameW(pathPtr, volume, _pathBufferChars) == 0) {
      return null;
    }
    final ok = _getVolumeInformationW(
      volume,
      nullptr,
      0,
      nullptr,
      nullptr,
      nullptr,
      fsName,
      _fileSystemNameChars,
    );
    if (ok == 0) return null;
    return (
      fileSystemName: fsName.toDartString(),
      isRemote: _getDriveTypeW(volume) == _driveRemote,
    );
  } finally {
    malloc.free(pathPtr);
    malloc.free(volume);
    malloc.free(fsName);
  }
}
