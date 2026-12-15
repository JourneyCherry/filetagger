import 'dart:io';

import 'package:filetagger/data/scanner/directory_timestamp_trust.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Windows 볼륨 판정', () {
    test('로컬 NTFS만 믿는다(이름의 대소문자는 가리지 않는다)', () {
      expect(
        isTrustedWindowsVolume(fileSystemName: 'NTFS', isRemote: false),
        isTrue,
      );
      expect(
        isTrustedWindowsVolume(fileSystemName: 'ntfs', isRemote: false),
        isTrue,
      );
    });

    test('네트워크 드라이브는 파일 시스템이 무엇이든 믿지 않는다', () {
      expect(
        isTrustedWindowsVolume(fileSystemName: 'NTFS', isRemote: true),
        isFalse,
      );
    });

    test('확인하지 않은 파일 시스템은 믿지 않는다', () {
      for (final name in ['FAT32', 'exFAT', 'ReFS', 'UDF', '']) {
        expect(
          isTrustedWindowsVolume(fileSystemName: name, isRemote: false),
          isFalse,
          reason: name,
        );
      }
    });
  });

  group('Linux 파일 시스템 판정', () {
    test('POSIX 규칙을 따르는 로컬 파일 시스템은 믿는다', () {
      for (final type in ['ext4', 'btrfs', 'xfs', 'tmpfs']) {
        expect(isTrustedLinuxFileSystem(type), isTrue, reason: type);
      }
    });

    test('네트워크·FUSE·FAT 계열은 믿지 않는다', () {
      for (final type in ['nfs', 'nfs4', 'cifs', 'fuseblk', 'vfat', 'exfat']) {
        expect(isTrustedLinuxFileSystem(type), isFalse, reason: type);
      }
    });
  });

  group('마운트 정보 해석', () {
    const sample =
        '22 28 0:21 / /proc rw,nosuid shared:12 - proc proc rw\n'
        '28 1 8:1 / / rw,relatime shared:1 - ext4 /dev/sda1 rw\n'
        r'40 28 8:17 / /mnt/my\040drive rw,relatime shared:20 - ntfs3 /dev/sdb1 rw'
        '\n'
        // 선택 필드가 하나도 없는 줄.
        '41 28 0:36 / /home/me/share rw,relatime - cifs //server/share rw\n'
        'not a mountinfo line\n'
        '\n';

    test('마운트 지점과 유형을 뽑고, 형식이 맞지 않는 줄은 건너뛴다', () {
      final mounts = parseMountInfo(sample);

      expect(mounts.map((m) => m.mountPoint), [
        '/proc',
        '/',
        '/mnt/my drive',
        '/home/me/share',
      ]);
      expect(mounts.map((m) => m.fileSystemType), [
        'proc',
        'ext4',
        'ntfs3',
        'cifs',
      ]);
    });

    test('경로의 8진 이스케이프를 되돌린다', () {
      final mounts = parseMountInfo(sample);
      expect(mounts[2].mountPoint, '/mnt/my drive');
    });
  });

  group('폴더를 담은 마운트 찾기', () {
    const mounts = [
      MountEntry('/', 'ext4'),
      MountEntry('/mnt/data', 'cifs'),
      MountEntry('/mnt/data/local', 'xfs'),
    ];

    test('가장 안쪽 마운트를 고른다(목록 순서와 무관)', () {
      expect(
        mountContaining('/mnt/data/local/x', mounts)?.fileSystemType,
        'xfs',
      );
      expect(
        mountContaining(
          '/mnt/data/local/x',
          mounts.reversed.toList(),
        )?.fileSystemType,
        'xfs',
      );
      expect(mountContaining('/mnt/data/x', mounts)?.fileSystemType, 'cifs');
    });

    test('마운트 지점 자신도 그 마운트에 든다', () {
      expect(mountContaining('/mnt/data', mounts)?.fileSystemType, 'cifs');
    });

    test('이름이 접두일 뿐인 형제는 그 마운트에 들지 않는다', () {
      expect(
        mountContaining('/mnt/database/x', mounts)?.fileSystemType,
        'ext4',
      );
    });

    test('담는 마운트가 없으면 null', () {
      expect(
        mountContaining('/elsewhere', const [MountEntry('/mnt', 'ext4')]),
        isNull,
      );
    });
  });

  test('실제 파일 시스템을 읽어도 예외 없이 판정기를 만든다', () async {
    // 플랫폼 조회(FFI·마운트 정보)의 배선이 깨지지 않았는지만 본다 — 결과는 테스트
    // 머신의 파일 시스템에 달려 있어 단정하지 않는다.
    final dir = await Directory.systemTemp.createTemp('filetagger_trust_test');
    try {
      final trust = DirectoryTimestampTrust.detect(dir.path);
      expect(trust.trusts(''), isA<bool>());
      expect(trust.trusts('sub/deeper'), isA<bool>());
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('고정 판정기는 경로와 무관하게 정해진 답을 준다', () {
    expect(const DirectoryTimestampTrust.fixed(true).trusts('a/b'), isTrue);
    expect(const DirectoryTimestampTrust.fixed(false).trusts(''), isFalse);
  });
}
