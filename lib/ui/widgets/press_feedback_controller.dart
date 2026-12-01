import 'package:flutter/material.dart';

/// 使用原按钮的手势判定；只有已经接受的点击才能补播快速轻点反馈。
class PressFeedbackController extends WidgetStatesController {
  int _activation = 0;
  int get activation => _activation;

  VoidCallback? wrap(VoidCallback? callback) => callback == null
      ? null
      : () {
          _activation++;
          notifyListeners();
          callback();
        };
}
