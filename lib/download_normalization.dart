import 'core_bridge.dart';
import 'media_pipeline.dart';

String _value(Object? value, [String fallback = '']) =>
    value == null || value == '' || value == 'unknown' || value == 'N/A'
    ? fallback
    : '$value';

/// FFmpegKit 的 profile 可能为枚举数字，FFprobe 则可能返回名称。
/// 枚举值属于各自编码，不能把 AAC 的 1 与 HEVC 的 1 混为一类。
String normalizationProfile(Map<String, dynamic> stream) {
  final raw = stream['profile'];
  final text = _value(raw).trim();
  final codec = _value(stream['codec_name']).toLowerCase();
  final number = raw is num && raw.isFinite && raw == raw.truncateToDouble()
      ? raw.toInt()
      : int.tryParse(text);
  final numericName = switch (codec) {
    'aac' => const {
      0: 'Main',
      1: 'LC',
      2: 'SSR',
      3: 'LTP',
      4: 'HE-AAC',
      22: 'LD',
      28: 'HE-AACv2',
      38: 'ELD',
    }[number],
    'hevc' => const {1: 'Main', 2: 'Main 10', 3: 'Main Still Picture'}[number],
    'h264' => const {
      66: 'Baseline',
      578: 'Constrained Baseline',
      77: 'Main',
      88: 'Extended',
      100: 'High',
      110: 'High 10',
      122: 'High 4:2:2',
      244: 'High 4:4:4 Predictive',
    }[number],
    _ => null,
  };
  if (numericName != null) return numericName;
  final names = switch (codec) {
    'aac' => const {
      'main': 'Main',
      'lc': 'LC',
      'aac lc': 'LC',
      'ssr': 'SSR',
      'ltp': 'LTP',
      'he-aac': 'HE-AAC',
      'he-aacv2': 'HE-AACv2',
      'ld': 'LD',
      'eld': 'ELD',
    },
    'hevc' => const {
      'main': 'Main',
      'main 10': 'Main 10',
      'main still picture': 'Main Still Picture',
    },
    'h264' => const {
      'baseline': 'Baseline',
      'constrained baseline': 'Constrained Baseline',
      'main': 'Main',
      'extended': 'Extended',
      'high': 'High',
      'high 10': 'High 10',
      'high 4:2:2': 'High 4:2:2',
      'high 4:4:4 predictive': 'High 4:4:4 Predictive',
    },
    _ => const <String, String>{},
  };
  return names[text.toLowerCase()] ?? text;
}

String _profileDescription(Map<String, dynamic> stream) {
  final name = normalizationProfile(stream);
  final raw = _value(stream['profile']);
  return name == raw ? name : '$name（原值=$raw）';
}

double mediaRotation(MediaProbe probe) {
  final sides = (probe.video['side_data_list'] as List? ?? []).whereType<Map>();
  final raw =
      sides
          .where((item) => item['rotation'] != null)
          .firstOrNull?['rotation'] ??
      (probe.video['tags'] as Map?)?['rotate'] ??
      0;
  final value = double.tryParse('$raw') ?? 0;
  return value.isFinite ? (value % 360 + 360) % 360 : 0;
}

/// 比较实际要拼接的首个视频/音频轨，不因封面、字幕或附加数据重编码。
String _videoEncodingFormat(MediaProbe probe) => [
  for (final key in ['codec_name', 'profile', 'width', 'height', 'pix_fmt'])
    key == 'profile'
        ? normalizationProfile(probe.video)
        : _value(probe.video[key]),
  _value(probe.video['sample_aspect_ratio'], '1:1'),
  mediaRotation(probe),
].join('|');
String mergeVideoFormat(MediaProbe probe) =>
    '${_videoEncodingFormat(probe)}|${_value(probe.video['time_base'])}';
String _audioEncodingFormat(MediaProbe probe) => probe.audio.isEmpty
    ? 'silent'
    : [
        for (final key in ['codec_name', 'profile', 'sample_rate', 'channels'])
          key == 'profile'
              ? normalizationProfile(probe.audio)
              : _value(probe.audio[key]),
        _value(probe.audio['channel_layout'], switch (probe.audio['channels']) {
          1 => 'mono',
          2 => 'stereo',
          _ => '',
        }),
      ].join('|');
String mergeAudioFormat(MediaProbe probe) => probe.audio.isEmpty
    ? 'silent'
    : '${_audioEncodingFormat(probe)}|${_value(probe.audio['time_base'], '1/${probe.audio['sample_rate']}')}';
String mergeMediaFormat(MediaProbe probe) =>
    '${mergeVideoFormat(probe)}|${mergeAudioFormat(probe)}';

/// 多数音轨不能由当前 AAC 编码器可靠生成时，使用独立的 LC 音频目标。
/// 视频沿用原参考集；全组相同则无需有损转码，未知 profile 仍拒绝猜测。
MediaProbe mergeNormalizationTarget(
  MediaProbe reference,
  Iterable<MediaProbe> inputs,
) {
  final audio = reference.audio;
  if (audio['codec_name'] != 'aac' ||
      !const {
        'Main',
        'SSR',
        'LTP',
        'HE-AAC',
        'HE-AACv2',
        'LD',
        'ELD',
      }.contains(normalizationProfile(audio)) ||
      inputs.every(
        (probe) => mergeAudioFormat(probe) == mergeAudioFormat(reference),
      )) {
    return reference;
  }
  final candidates = inputs
      .where(
        (probe) =>
            probe.audio['codec_name'] == 'aac' &&
            normalizationProfile(probe.audio) == 'LC',
      )
      .toList();
  final groups = <String, List<MediaProbe>>{};
  for (final probe in candidates) {
    (groups[mergeAudioFormat(probe)] ??= []).add(probe);
  }
  final ordered = groups.values.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  final target = Map<String, dynamic>.of(
    ordered.isEmpty ? audio : ordered.first.first.audio,
  );
  final sampleRate = int.tryParse('${target['sample_rate']}') ?? 48000;
  final channels = int.tryParse('${target['channels']}') ?? 2;
  if (sampleRate <= 0 || channels <= 0) {
    throw AppFailure('目标音频采样率或声道数无效，原文件已保留');
  }
  target.addAll({
    'codec_type': 'audio',
    'codec_name': 'aac',
    'profile': 'LC',
    'sample_rate': '$sampleRate',
    'channels': channels,
    'time_base': '1/$sampleRate',
  });
  return MediaProbe({
    ...reference.raw,
    'streams': [reference.video, target],
  });
}

/// 优先使用有效平均帧率；不把异常的时间戳公倍数当成真实输出帧率。
String? normalizationFrameRate(MediaProbe reference) {
  for (final key in ['avg_frame_rate', 'r_frame_rate']) {
    final raw = _value(reference.video[key]);
    final parts = raw.split('/');
    final numerator = double.tryParse(parts.first);
    final denominator = parts.length == 2 ? double.tryParse(parts.last) : 1.0;
    if (parts.length > 2 ||
        numerator == null ||
        denominator == null ||
        denominator <= 0) {
      continue;
    }
    final fps = numerator / denominator;
    if (fps.isFinite && fps >= 1 && fps <= 120) return raw;
  }
  return null;
}

String normalizationMode(MediaProbe input, MediaProbe reference) {
  final video = _videoEncodingFormat(input) != _videoEncodingFormat(reference);
  final audio = _audioEncodingFormat(input) != _audioEncodingFormat(reference);
  return video && audio
      ? '转换视频与音频'
      : video
      ? '转换视频，复制音频'
      : audio
      ? '复制视频，转换音频'
      : '仅调整封装，不重编码';
}

String normalizationSummary(MediaProbe probe) {
  final video = probe.video, audio = probe.audio;
  return '${_value(video['codec_name'], '未知视频')} ${video['width']}×${video['height']} '
      '${_profileDescription(video)}，帧率 ${normalizationFrameRate(probe) ?? '保留原时间戳'}，'
      '视频时间基 ${_value(video['time_base'], '未知')}；'
      '时长 ${probe.duration.toStringAsFixed(1)} 秒，${_value(video['pix_fmt'])}，'
      '${audio.isEmpty ? '无音轨' : '${audio['codec_name']} ${_profileDescription(audio)} ${audio['sample_rate']}Hz ${audio['channels']}声道'}';
}

String normalizationMismatch(MediaProbe actual, MediaProbe target) {
  final differences = <String>[];
  for (final key in [
    'codec_name',
    'profile',
    'width',
    'height',
    'pix_fmt',
    'time_base',
  ]) {
    final actualValue = key == 'profile'
        ? normalizationProfile(actual.video)
        : _value(actual.video[key]);
    final targetValue = key == 'profile'
        ? normalizationProfile(target.video)
        : _value(target.video[key]);
    if (actualValue != targetValue) {
      differences.add('视频$key：${actual.video[key]} → ${target.video[key]}');
    }
  }
  if (_value(actual.video['sample_aspect_ratio'], '1:1') !=
      _value(target.video['sample_aspect_ratio'], '1:1')) {
    differences.add(
      '像素宽高比：${actual.video['sample_aspect_ratio']} → ${target.video['sample_aspect_ratio']}',
    );
  }
  if (mediaRotation(actual) != mediaRotation(target)) {
    differences.add('画面方向不一致');
  }
  if (mergeAudioFormat(actual) != mergeAudioFormat(target)) {
    differences.add(
      '音频格式：${mergeAudioFormat(actual)} → ${mergeAudioFormat(target)}',
    );
  }
  return differences.join('；');
}

/// 只编码不相同的轨道，编码目标取多数分集而非另造统一规格。
bool canRetryAndroidHevc(Object error, MediaProbe input, MediaProbe target) {
  final message = error.toString().toLowerCase();
  return _value(target.video['codec_name']) == 'hevc' &&
      normalizationProfile(target.video) == 'Main' &&
      _value(target.video['pix_fmt']) == 'yuv420p' &&
      _videoEncodingFormat(input) != _videoEncodingFormat(target) &&
      message.contains('libx265') &&
      message.contains('invalid or incompatible profile set: main.');
}

int _androidHevcBitrate(MediaProbe target) {
  final declared = int.tryParse(_value(target.video['bit_rate']));
  if (declared != null && declared > 0) return declared.clamp(500000, 16000000);
  final width = target.video['width'] as int;
  final height = target.video['height'] as int;
  // 没有轨道码率时给 1080p 30fps 约 4Mbps，避免设备编码器使用零码率默认值。
  final rate = normalizationFrameRate(target)?.split('/') ?? ['30'];
  final fps =
      double.parse(rate.first) /
      (rate.length == 2 ? double.parse(rate.last) : 1);
  return (width * height * fps * .065).round().clamp(1000000, 16000000);
}

List<String> normalizationArguments(
  String source,
  String output,
  MediaProbe reference, {
  required MediaProbe input,
  bool androidHevc = false,
}) {
  // 时间基由 MP4 muxer 调整，不为容器元数据差异重编码视频或音频。
  final copyVideo =
      _videoEncodingFormat(input) == _videoEncodingFormat(reference);
  final copyAudio =
      _audioEncodingFormat(input) == _audioEncodingFormat(reference);
  final video = reference.video;
  final audio = reference.audio;
  final silence = audio.isNotEmpty && input.audio.isEmpty;
  final codec = _value(video['codec_name']);
  final encoder = switch (codec) {
    'h264' => 'libx264',
    'hevc' => 'libx265',
    'mpeg4' => 'mpeg4',
    _ => '',
  };
  if (!copyVideo && encoder.isEmpty) {
    throw AppFailure('目标视频编码 $codec 暂不支持单集转换，原文件已保留');
  }
  final audioCodec = _value(audio['codec_name']);
  final audioEncoder = switch (audioCodec) {
    'aac' => 'aac',
    'mp3' => 'libmp3lame',
    'ac3' => 'ac3',
    'eac3' => 'eac3',
    'opus' => 'libopus',
    'alac' => 'alac',
    'flac' => 'flac',
    _ => '',
  };
  if (audio.isNotEmpty && !copyAudio && audioEncoder.isEmpty) {
    throw AppFailure('目标音频编码 $audioCodec 暂不支持单集转换，原文件已保留');
  }
  if (!copyAudio &&
      audioCodec == 'aac' &&
      normalizationProfile(audio) != 'LC') {
    throw AppFailure(
      '目标音频为 ${_profileDescription(audio)}，当前 AAC 编码器不能可靠生成同规格音轨；'
      '已停止转换并保留原文件。输入：${normalizationSummary(input)}；目标：${normalizationSummary(reference)}',
    );
  }
  final width = video['width'], height = video['height'];
  if (!copyVideo &&
      (width is! int || height is! int || width <= 0 || height <= 0)) {
    throw AppFailure('目标分集画面尺寸无效，不能转换');
  }
  final rate = normalizationFrameRate(reference);
  final timeBase = _value(video['time_base']).split('/');
  final timescale = timeBase.length == 2 && timeBase[0] == '1'
      ? int.tryParse(timeBase[1])
      : null;
  if (!copyVideo && (timescale == null || timescale <= 0)) {
    throw AppFailure('目标视频时间基 ${video['time_base']} 不可可靠复现，原文件已保留');
  }
  final profile = normalizationProfile(video).toLowerCase();
  final videoProfile = switch (profile) {
    'constrained baseline' || 'baseline' => 'baseline',
    'main' => 'main',
    'high' => 'high',
    'high 10' => 'high10',
    'main 10' => 'main10',
    _ => '',
  };
  if (!copyVideo &&
      (codec == 'h264' || codec == 'hevc') &&
      videoProfile.isEmpty) {
    throw AppFailure(
      '目标视频 profile ${_profileDescription(video)} 暂不支持可靠匹配，原文件已保留',
    );
  }
  if (androidHevc &&
      (codec != 'hevc' ||
          profile != 'main' ||
          _value(video['pix_fmt']) != 'yuv420p' ||
          copyVideo)) {
    throw AppFailure('设备 HEVC 回退只允许需要视频转换的 8 位 Main 目标');
  }
  final sampleRate = _value(audio['sample_rate'], '48000');
  final channels = _value(audio['channels'], '2');
  final layout = _value(
    audio['channel_layout'],
    channels == '1' ? 'mono' : 'stereo',
  );
  final rotation =
      ((mediaRotation(reference) - mediaRotation(input)) % 360 + 360) % 360;
  final orient = switch (rotation.round()) {
    90 => 'transpose=clock,',
    180 => 'hflip,vflip,',
    270 => 'transpose=cclock,',
    0 => '',
    _ => throw AppFailure('非直角旋转暂不支持单集转换，原文件已保留'),
  };
  return [
    '-threads',
    '2',
    '-noautorotate',
    '-i',
    source,
    if (silence) ...['-f', 'lavfi', '-i', 'anullsrc=r=$sampleRate:cl=$layout'],
    '-map',
    '0:v:0',
    if (audio.isNotEmpty) ...['-map', silence ? '1:a:0' : '0:a:0'],
    '-c:v',
    copyVideo
        ? 'copy'
        : androidHevc
        ? 'hevc_mediacodec'
        : encoder,
    if (!copyVideo) ...[
      '-threads',
      '2',
      '-filter_threads',
      '1',
      '-vf',
      '${orient}scale=$width:$height:force_original_aspect_ratio=decrease:force_divisible_by=2,'
          'pad=$width:$height:(ow-iw)/2:(oh-ih)/2,'
          'setsar=${_value(video['sample_aspect_ratio'], '1:1').replaceAll(':', '/')}',
      if (rate != null) ...['-r', rate] else ...['-fps_mode', 'passthrough'],
      if (!androidHevc && (codec == 'h264' || codec == 'hevc')) ...[
        '-preset',
        'veryfast',
        '-crf',
        '20',
      ],
      if (!androidHevc && codec == 'hevc') ...[
        '-x265-params',
        'pools=2:frame-threads=2',
      ],
      if (androidHevc) ...[
        '-ndk_codec',
        '1',
        '-bitrate_mode',
        'vbr',
        '-b:v',
        '${_androidHevcBitrate(reference)}',
        '-bf',
        '0',
      ],
      if (videoProfile.isNotEmpty && (codec == 'h264' || codec == 'hevc')) ...[
        '-profile:v',
        videoProfile,
      ],
      '-pix_fmt',
      androidHevc ? 'nv12' : _value(video['pix_fmt'], 'yuv420p'),
      for (final entry in const {
        'color_range': '-color_range',
        'color_space': '-colorspace',
        'color_transfer': '-color_trc',
        'color_primaries': '-color_primaries',
      }.entries)
        if (_value(video[entry.key]).isNotEmpty) ...[
          entry.value,
          '${video[entry.key]}',
        ],
    ],
    if (timescale != null && timescale > 0) ...[
      '-video_track_timescale',
      '$timescale',
    ],
    if (audio.isNotEmpty) ...[
      '-c:a',
      copyAudio ? 'copy' : audioEncoder,
      if (!copyAudio) ...[
        '-ar',
        sampleRate,
        '-ac',
        channels,
        '-channel_layout',
        layout,
        if (audioCodec == 'aac') ...['-profile:a', 'aac_low'],
        if (input.duration.isFinite && input.duration > 0) ...['-af', 'apad'],
      ],
    ],
    if (input.duration.isFinite && input.duration > 0) ...[
      '-t',
      '${input.duration}',
    ],
    '-map_metadata',
    '-1',
    '-metadata:s:v:0',
    'rotate=${mediaRotation(reference)}',
    '-f',
    'mp4',
    output,
  ];
}
