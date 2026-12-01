class DownloadPreferences {
  const DownloadPreferences({
    this.quality = 0,
    this.includeVip = false,
    this.danmaku = true,
  });
  static const qualities = [0, 1080, 720, 480];
  final int quality;
  final bool includeVip;
  final bool danmaku;
  String get qualityLabel => quality == 0 ? '自动 · 优先高清' : '${quality}P';

  DownloadPreferences copyWith({
    int? quality,
    bool? includeVip,
    bool? danmaku,
  }) => DownloadPreferences(
    quality: quality ?? this.quality,
    includeVip: includeVip ?? this.includeVip,
    danmaku: danmaku ?? this.danmaku,
  );

  factory DownloadPreferences.fromJson(Map<String, dynamic> json) {
    final quality = json['quality'] ?? 0;
    final includeVip = json['includeVip'] ?? false;
    final danmaku = json['danmaku'] ?? true;
    if (quality is! int ||
        !qualities.contains(quality) ||
        includeVip is! bool ||
        danmaku is! bool) {
      throw const FormatException('下载偏好无效');
    }
    return DownloadPreferences(
      quality: quality,
      includeVip: includeVip,
      danmaku: danmaku,
    );
  }

  Map<String, dynamic> toJson() => {
    'quality': quality,
    'includeVip': includeVip,
    'danmaku': danmaku,
  };
}
