import 'package:flutter/material.dart';

import 'models.dart';

Future<Connection?> editConnection(
  BuildContext context, [
  Connection? original,
]) => showDialog<Connection>(
  context: context,
  builder: (_) => _ConnectionDialog(original),
);

class _ConnectionDialog extends StatefulWidget {
  const _ConnectionDialog(this.original);
  final Connection? original;

  @override
  State<_ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<_ConnectionDialog> {
  final _form = GlobalKey<FormState>();
  late String _name = widget.original?.name ?? '';
  late String _region = widget.original?.region ?? 'cn-beijing';
  late String _endpoint = widget.original?.endpoint ?? '';
  late String _ak = widget.original?.credentials?.accessKey ?? '';
  late String _sk = widget.original?.credentials?.secretKey ?? '';
  late String _token = widget.original?.credentials?.token ?? '';
  late bool _remember = widget.original?.remember ?? false;

  @override
  Widget build(BuildContext context) {
    final existing = widget.original;
    return AlertDialog(
      title: Text(existing == null ? '新建连接' : '编辑连接'),
      content: SizedBox(
        width: 466,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _field(
                  '连接名称',
                  _name,
                  (v) => _name = v,
                  required: true,
                  autofocus: true,
                ),
                _field(
                  '地域',
                  _region,
                  (v) => _region = v,
                  validate: (v) =>
                      validRegion(v.trim()) ? null : '例如 cn-beijing',
                ),
                _field(
                  'HTTPS Endpoint（可选）',
                  _endpoint,
                  (v) => _endpoint = v,
                  validate: (value) => _endpointError(value, _region),
                ),
                _field(
                  'Access Key ID',
                  _ak,
                  (v) => _ak = v,
                  required: true,
                  secret: true,
                ),
                _field(
                  'Secret Access Key',
                  _sk,
                  (v) => _sk = v,
                  required: true,
                  secret: true,
                ),
                _field(
                  'STS Token（可选）',
                  _token,
                  (v) => _token = v,
                  secret: true,
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('在此 Windows 账户下记住凭证'),
                  value: _remember,
                  onChanged: (value) => setState(() => _remember = value!),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (!_form.currentState!.validate()) return;
            final region = _region.trim();
            Navigator.pop(
              context,
              Connection(
                id:
                    existing?.id ??
                    DateTime.now().microsecondsSinceEpoch.toString(),
                name: _name.trim(),
                region: region,
                endpoint: endpointFor(_endpoint, region),
                credentials: Credentials(_ak.trim(), _sk.trim(), _token.trim()),
                remember: _remember,
                saved: existing?.saved,
              ),
            );
          },
          child: const Text('保存并连接'),
        ),
      ],
    );
  }
}

Future<BucketTarget?> addBucketDialog(
  BuildContext context,
  Connection connection, {
  String? initial,
}) {
  final form = GlobalKey<FormState>();
  var address = initial ?? '';
  var region = connection.region;
  var endpoint = '';
  return showDialog<BucketTarget>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('添加桶或授权目录'),
      content: SizedBox(
        width: 430,
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _field(
                'TOS 路径',
                address,
                (v) => address = v,
                autofocus: true,
                validate: (v) {
                  try {
                    final parsed = parseTosAddress(v);
                    if (parsed.key.isNotEmpty && !parsed.key.endsWith('/')) {
                      return '授权目录请以 / 结尾。';
                    }
                    return null;
                  } on FormatException catch (error) {
                    return error.message.toString();
                  }
                },
              ),
              _field(
                '地域',
                region,
                (v) => region = v,
                validate: (v) =>
                    validRegion(v.trim()) ? null : '例如 cn-shanghai',
              ),
              _field(
                'HTTPS Endpoint（可选）',
                endpoint,
                (v) => endpoint = v,
                validate: (value) => _endpointError(value, region),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (!form.currentState!.validate()) return;
            final parsed = parseTosAddress(address);
            final chosenRegion = region.trim();
            final host = endpoint.isEmpty && chosenRegion == connection.region
                ? connection.endpoint
                : endpointFor(endpoint, chosenRegion);
            Navigator.pop(
              context,
              BucketTarget(
                connection.id,
                parsed.bucket,
                chosenRegion,
                host,
                parsed.key,
              ),
            );
          },
          child: const Text('添加并打开'),
        ),
      ],
    ),
  );
}

String? _endpointError(String value, String region) {
  try {
    endpointFor(value, region.trim());
    return null;
  } on FormatException {
    return '请输入有效的 HTTPS 地域 Endpoint。';
  }
}

Widget _field(
  String label,
  String initial,
  ValueChanged<String> onChanged, {
  bool autofocus = false,
  bool secret = false,
  bool required = false,
  String? Function(String)? validate,
}) => Padding(
  padding: const EdgeInsets.only(bottom: 12),
  child: TextFormField(
    initialValue: initial,
    onChanged: onChanged,
    autofocus: autofocus,
    obscureText: secret,
    autocorrect: !secret,
    enableSuggestions: !secret,
    decoration: InputDecoration(labelText: label),
    validator: (value) {
      final text = value ?? '';
      if (required && text.trim().isEmpty) return '请填写$label。';
      return validate?.call(text);
    },
  ),
);

Future<String?> askName(BuildContext context, String title, String initial) {
  final form = GlobalKey<FormState>();
  var value = initial;
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Form(
        key: form,
        child: _field(
          '名称',
          value,
          (name) => value = name,
          required: true,
          autofocus: true,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) Navigator.pop(context, value);
          },
          child: const Text('确定'),
        ),
      ],
    ),
  );
}

Future<bool> confirm(
  BuildContext context,
  String title,
  String message,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SelectableText(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;
