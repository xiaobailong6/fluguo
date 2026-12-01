import 'package:flutter/material.dart';

import 'glass/glass_feedback.dart';
import 'press_feedback_controller.dart';

/// 为原 Material 按钮提供绘制反馈；builder 只随父级更新，不随动画帧重建。
class ButtonFeedback extends StatefulWidget {
  const ButtonFeedback({super.key, required this.builder});

  final Widget Function(BuildContext, PressFeedbackController) builder;

  @override
  State<ButtonFeedback> createState() => _ButtonFeedbackState();
}

class _ButtonFeedbackState extends State<ButtonFeedback> {
  final _feedback = PressFeedbackController();

  @override
  void dispose() {
    _feedback.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GlassFeedback(
    controller: _feedback,
    decorate: false,
    child: widget.builder(context, _feedback),
  );
}
