import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

class ServerExportAction extends StatelessWidget {
  const ServerExportAction(
      {super.key, required this.onCopy, required this.onSave});
  final VoidCallback onCopy;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) => Expanded(
          child: Material(
        color: Colors.blue,
        child: InkWell(
          onTap: onCopy,
          onLongPress: onSave,
          child: const SizedBox.expand(
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                Icon(CupertinoIcons.square_arrow_up, color: Colors.white),
                SizedBox(height: 4),
                Text('导出', style: TextStyle(color: Colors.white)),
              ])),
        ),
      ));
}
