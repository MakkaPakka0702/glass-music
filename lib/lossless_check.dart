import 'dart:io';
import 'dart:typed_data';

enum LosslessVerdict { genuine, fake, suspicious, lossy, unknown }

extension LosslessVerdictText on LosslessVerdict {
  String get text => switch (this) {
        LosslessVerdict.genuine => '真无损',
        LosslessVerdict.fake => '假无损',
        LosslessVerdict.suspicious => '可疑',
        LosslessVerdict.lossy => '有损',
        LosslessVerdict.unknown => '未知',
      };
}

class LosslessResult {
  LosslessResult({
    required this.verdict,
    required this.container,
    required this.detail,
    this.sampleRate,
    this.bitsPerSample,
    this.channels,
    this.bitrateKbps,
  });

  final LosslessVerdict verdict;
  final String container;
  final String detail;
  final int? sampleRate;
  final int? bitsPerSample;
  final int? channels;
  final double? bitrateKbps;

  bool get isLossless => verdict == LosslessVerdict.genuine;
  bool get isLossy =>
      verdict == LosslessVerdict.lossy || verdict == LosslessVerdict.fake;

  static String _rate(int? hz) {
    if (hz == null) return '?';
    if (hz % 1000 == 0) return '${hz ~/ 1000}kHz';
    return '${(hz / 1000).toStringAsFixed(1)}kHz';
  }

  /// 例如 "FLAC 16bit/44.1kHz 897kbps"
  String get specText {
    final parts = <String>[container];
    if (bitsPerSample != null) {
      parts.add('${bitsPerSample}bit/${_rate(sampleRate)}');
    } else if (sampleRate != null) {
      parts.add(_rate(sampleRate));
    }
    if (bitrateKbps != null) {
      parts.add('${bitrateKbps!.toStringAsFixed(0)}kbps');
    }
    return parts.join(' ');
  }
}

class LosslessChecker {
  static const String _ua =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/126.0 Mobile Safari/537.36';

  // ============================================================ 检查本地文件
  static Future<LosslessResult> check(File file) async {
    final name = file.uri.pathSegments.last;
    final dot = name.lastIndexOf('.');
    final ext = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';

    try {
      final size = await file.length();
      final raf = await file.open();
      Uint8List head;
      try {
        head = await raf.read(64 * 1024);
      } finally {
        await raf.close();
      }
      return analyze(head, size, ext);
    } catch (e) {
      return LosslessResult(
        verdict: LosslessVerdict.unknown,
        container: '未知',
        detail: '读取失败：$e',
      );
    }
  }

  // ============================================================ 探测远程地址
  /// 只读前 64KB，不会把整首歌下载下来
  static Future<LosslessResult> probeUrl(String url, {String ext = ''}) async {
    final client = HttpClient();
    try {
      final uri = Uri.parse(url);
      final req = await client.getUrl(uri);
      req.headers.set('Range', 'bytes=0-65535');
      req.headers.set('User-Agent', _ua);
      req.headers.set('Referer', '${uri.scheme}://${uri.host}/');

      final res = await req.close();
      if (res.statusCode >= 400) {
        return LosslessResult(
          verdict: LosslessVerdict.unknown,
          container: '未知',
          detail: 'HTTP ${res.statusCode}，无法探测',
        );
      }

      final rangeTotal = res.headers.value('content-range')?.split('/').last;
      final total = int.tryParse(rangeTotal ?? '') ??
          (res.contentLength > 0 ? res.contentLength : -1);

      final builder = BytesBuilder(copy: false);
      await for (final chunk in res) {
        builder.add(chunk);
        if (builder.length >= 64 * 1024) break;
      }
      final bytes = builder.takeBytes();

      return analyze(bytes, total, ext);
    } catch (e) {
      return LosslessResult(
        verdict: LosslessVerdict.unknown,
        container: '未知',
        detail: '探测失败：$e',
      );
    } finally {
      client.close(force: true);
    }
  }

  // ============================================================ 核心分析
  static LosslessResult analyze(Uint8List b, int fileSize, String ext) {
    if (b.length < 16) {
      return LosslessResult(
        verdict: LosslessVerdict.unknown,
        container: '空文件',
        detail: '内容过短，无法识别',
      );
    }

    final declaredLossless = ext == 'flac' || ext == 'wav' || ext == 'ape';

    // ---------------- FLAC ----------------
    if (b[0] == 0x66 && b[1] == 0x4C && b[2] == 0x61 && b[3] == 0x43) {
      final info = _readFlacStreamInfo(b);
      final rate = info?['rate'] as int?;
      final bits = info?['bits'] as int?;
      final ch = info?['channels'] as int?;
      final total = info?['total'] as int?;

      double? kbps;
      if (rate != null && total != null && total > 0 && fileSize > 0) {
        final seconds = total / rate;
        if (seconds > 0) kbps = (fileSize * 8) / seconds / 1000;
      }

      if (info == null) {
        return LosslessResult(
          verdict: LosslessVerdict.suspicious,
          container: 'FLAC',
          detail: 'FLAC 头存在但 STREAMINFO 解析失败，文件可能被截断',
        );
      }

      if (kbps != null && kbps < 400) {
        return LosslessResult(
          verdict: LosslessVerdict.suspicious,
          container: 'FLAC',
          detail: 'FLAC 容器正常，但平均码率仅 ${kbps.toStringAsFixed(0)}kbps，'
              '远低于正常无损水平，很可能是由低码率有损音频转码',
          sampleRate: rate,
          bitsPerSample: bits,
          channels: ch,
          bitrateKbps: kbps,
        );
      }

      final hiRes =
          (bits != null && bits >= 24) || (rate != null && rate > 48000);

      return LosslessResult(
        verdict: LosslessVerdict.genuine,
        container: hiRes ? 'FLAC Hi-Res' : 'FLAC',
        detail: hiRes ? '真无损，高解析参数正常' : '真无损，容器与参数校验通过',
        sampleRate: rate,
        bitsPerSample: bits,
        channels: ch,
        bitrateKbps: kbps,
      );
    }

    // ---------------- MP3 ----------------
    final isMp3 = (b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) ||
        (b[0] == 0xFF && (b[1] & 0xE0) == 0xE0);

    if (isMp3) {
      if (declaredLossless) {
        return LosslessResult(
          verdict: LosslessVerdict.fake,
          container: 'MP3',
          detail: '文件后缀为 .$ext，但数据实际是 MP3 —— 典型的假无损',
        );
      }
      return LosslessResult(
        verdict: LosslessVerdict.lossy,
        container: 'MP3',
        detail: '有损格式，属正常情况',
      );
    }

    // ---------------- MP4 容器（M4A / ALAC / AAC）----------------
    if (b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70) {
      final ascii =
          String.fromCharCodes(b.length > 4096 ? b.sublist(0, 4096) : b);

      if (ascii.contains('alac')) {
        if (ext == 'flac') {
          return LosslessResult(
            verdict: LosslessVerdict.fake,
            container: 'ALAC',
            detail: '后缀为 .flac，但数据实际是 ALAC（无损但格式不符）',
          );
        }
        return LosslessResult(
          verdict: LosslessVerdict.genuine,
          container: 'ALAC',
          detail: '真无损（Apple Lossless）',
        );
      }

      if (declaredLossless) {
        return LosslessResult(
          verdict: LosslessVerdict.fake,
          container: 'M4A/AAC',
          detail: '后缀为 .$ext，但数据实际是 AAC 有损编码',
        );
      }
      return LosslessResult(
        verdict: LosslessVerdict.lossy,
        container: 'M4A/AAC',
        detail: '有损格式，属正常情况',
      );
    }

    // ---------------- WAV ----------------
    if (b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46) {
      return LosslessResult(
        verdict: LosslessVerdict.genuine,
        container: 'WAV',
        detail: '未压缩 PCM，属于无损（体积较大）',
      );
    }

    // ---------------- OGG ----------------
    if (b[0] == 0x4F && b[1] == 0x67 && b[2] == 0x67 && b[3] == 0x53) {
      return LosslessResult(
        verdict: LosslessVerdict.lossy,
        container: 'OGG',
        detail: '通常为 Vorbis 有损编码',
      );
    }

    return LosslessResult(
      verdict: LosslessVerdict.unknown,
      container: '未知',
      detail: '无法识别的音频容器',
    );
  }

  /// 解析 FLAC 的 STREAMINFO 元数据块
  static Map<String, int>? _readFlacStreamInfo(Uint8List b) {
    var pos = 4;
    var guard = 0;

    while (pos + 4 <= b.length && guard++ < 64) {
      final type = b[pos] & 0x7F;
      final len = (b[pos + 1] << 16) | (b[pos + 2] << 8) | b[pos + 3];

      if (type == 0 && len >= 34) {
        final d = pos + 4;
        if (d + 18 > b.length) return null;

        final rate = (b[d + 10] << 12) | (b[d + 11] << 4) | (b[d + 12] >> 4);
        final channels = ((b[d + 12] >> 1) & 0x07) + 1;
        final bits = (((b[d + 12] & 0x01) << 4) | (b[d + 13] >> 4)) + 1;
        final total = ((b[d + 13] & 0x0F) << 32) |
            (b[d + 14] << 24) |
            (b[d + 15] << 16) |
            (b[d + 16] << 8) |
            b[d + 17];

        return {
          'rate': rate,
          'channels': channels,
          'bits': bits,
          'total': total,
        };
      }

      if (len <= 0) return null;
      pos += 4 + len;
    }
    return null;
  }
}