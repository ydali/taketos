import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tos/tos.dart' show TosCancellation, TosCancelled;

import 'browser.dart';
import 'models.dart';
import 'schedule_models.dart';
import 'scheduled_upload.dart';
import 'transfer_history.dart';

part 'object_operation_dialog.dart';
part 'scheduled_upload_dialog.dart';

const _dialogBarrier = Color(0x420c1618);
const _dialogBodyPadding = EdgeInsets.symmetric(horizontal: 20, vertical: 16);

class _WorkspaceDialog extends StatelessWidget {
  const _WorkspaceDialog({
    required this.id,
    required this.title,
    required this.width,
    required this.body,
    required this.footer,
    this.closeEnabled = true,
  });

  final String id;
  final String title;
  final double width;
  final Widget body;
  final Widget footer;
  final bool closeEnabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const radius = 14.0;
    final outline = _dialogBorder(
      context,
      light: const Color(0xff8d959a),
      dark: const Color(0xff68737a),
    );
    final overlay = WidgetStateProperty<Color?>.fromMap({
      WidgetState.pressed: colors.onSurface.withValues(alpha: 0.08),
      WidgetState.focused: colors.onSurface.withValues(alpha: 0.09),
      WidgetState.hovered: colors.onSurface.withValues(alpha: 0.05),
      WidgetState.any: Colors.transparent,
    });
    return Theme(
      data: theme.copyWith(
        splashFactory: NoSplash.splashFactory,
        textButtonTheme: TextButtonThemeData(
          style: (theme.textButtonTheme.style ?? const ButtonStyle()).copyWith(
            overlayColor: overlay,
            splashFactory: NoSplash.splashFactory,
          ),
        ),
        iconButtonTheme: IconButtonThemeData(
          style: (theme.iconButtonTheme.style ?? const ButtonStyle()).copyWith(
            overlayColor: overlay,
            splashFactory: NoSplash.splashFactory,
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: (theme.filledButtonTheme.style ?? const ButtonStyle())
              .copyWith(splashFactory: NoSplash.splashFactory),
        ),
      ),
      child: Dialog(
        key: ValueKey('$id-dialog'),
        constraints: BoxConstraints(maxWidth: width),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        backgroundColor: outline.color,
        elevation: 0,
        clipBehavior: Clip.none,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(radius)),
        ),
        child: Padding(
          key: ValueKey('$id-outline'),
          padding: EdgeInsets.all(outline.width),
          child: Material(
            color: colors.surface,
            borderRadius: BorderRadius.circular(radius - outline.width),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 11, 12, 11),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          namesRoute: true,
                          child: Text(
                            title,
                            style: theme.dialogTheme.titleTextStyle,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: closeEnabled
                            ? () => Navigator.pop(context)
                            : null,
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
                    ],
                  ),
                ),
                _dialogRule(context),
                Flexible(child: body),
                _dialogRule(context),
                footer,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Widget _dialogRule(BuildContext context) => SizedBox(
  height: 1 / MediaQuery.devicePixelRatioOf(context),
  child: ColoredBox(
    color: Theme.of(context).brightness == Brightness.dark
        ? const Color(0xff43494d)
        : const Color(0xffd7dadd),
  ),
);

Widget _dialogFooter(List<Widget> actions) => Padding(
  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
  child: Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
);

Future<TransferSettings?> editTransferSettings(
  BuildContext context,
  TransferSettings settings,
) {
  final form = GlobalKey<FormState>();
  final values = {
    for (final option in TransferOption.values)
      option: settings[option].toString(),
  };
  return showDialog<TransferSettings>(
    context: context,
    barrierColor: _dialogBarrier,
    builder: (context) => _WorkspaceDialog(
      id: 'transfer-settings',
      title: '传输设置',
      width: 440,
      body: SingleChildScrollView(
        padding: _dialogBodyPadding,
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final option in TransferOption.values) ...[
                if (option != TransferOption.values.first)
                  const SizedBox(height: 12),
                _dialogField(
                  context,
                  option.label,
                  values[option]!,
                  (value) => values[option] = value,
                  keyboardType: TextInputType.number,
                  suffix: option.unit,
                  validate: (value) =>
                      option.accepts(int.tryParse(value.trim()))
                      ? null
                      : '请输入 ${option.min} 到 ${option.max} 之间的整数。',
                ),
              ],
            ],
          ),
        ),
      ),
      footer: _dialogFooter([
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        const SizedBox(width: 8),
        FilledButton(
          onPressed: () {
            if (!form.currentState!.validate()) return;
            Navigator.pop(
              context,
              TransferSettings(
                values.map(
                  (key, value) => MapEntry(key, int.parse(value.trim())),
                ),
              ),
            );
          },
          child: const Text('保存'),
        ),
      ]),
    ),
  );
}

Future<void> editConnection(
  BuildContext context,
  BrowserController browser, {
  Connection? original,
  String initialPath = '',
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  barrierColor: _dialogBarrier,
  builder: (_) => _ConnectionDialog(browser, original, initialPath),
);

class _ConnectionDialog extends StatefulWidget {
  const _ConnectionDialog(this.browser, this.original, this.initialPath);
  final BrowserController browser;
  final Connection? original;
  final String initialPath;

  @override
  State<_ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<_ConnectionDialog> {
  var _form = GlobalKey<FormState>();
  final _endpointFocus = FocusNode(debugLabel: 'AK Endpoint');
  Connection? _profile;
  String _region = 'cn-beijing';
  String _endpoint = '';
  String _ak = '';
  String _sk = '';
  String _token = '';
  String _path = '';
  String _remark = '';
  bool _custom = false;
  bool _https = true;
  bool _remember = false;
  bool _autoLogin = false;
  bool _connecting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _path = widget.initialPath;
    final original = widget.original;
    if (original != null) _fill(original);
  }

  @override
  void dispose() {
    _endpointFocus.dispose();
    super.dispose();
  }

  void _fill(Connection profile, {bool fromHistory = false}) {
    final secret = fromHistory
        ? profile.rememberedCredentials
        : profile.credentials ?? profile.rememberedCredentials;
    _profile = profile;
    _region = profile.region;
    _endpoint = profile.customEndpoint ? profile.endpoint : '';
    _ak = profile.accessKeyId;
    _sk = secret?.secretKey ?? '';
    _token = secret?.token ?? '';
    _path = profile.accessPath;
    _remark = profile.name == '-' ? '' : profile.name;
    _custom = profile.customEndpoint;
    _https = profile.https;
    _remember = profile.remember;
    _autoLogin = profile.autoLogin && _remember;
    _error = null;
    _form = GlobalKey<FormState>();
  }

  Future<void> _useHistory() async {
    final selected = await _connectionHistory(context, widget.browser);
    if (mounted && selected != null) {
      setState(() => _fill(selected, fromHistory: true));
    }
  }

  Future<void> _submit() async {
    if (_connecting || !_form.currentState!.validate()) return;
    final region = _region.trim();
    final endpoint = endpointFor(
      _custom ? _endpoint : '',
      region,
      https: _https,
    );
    final parsed = _path.trim().isEmpty ? null : parseTosAddress(_path);
    final accessPath = parsed == null
        ? ''
        : tosAddress(parsed.bucket, parsed.key);
    final previous =
        _profile ??
        widget.browser.connections
            .where(
              (profile) =>
                  profile.accessKeyId == _ak.trim() &&
                  profile.region == region &&
                  profile.endpoint == endpoint &&
                  profile.customEndpoint == _custom &&
                  profile.accessPath == accessPath,
            )
            .firstOrNull;
    final remark = _remark.trim();
    final profile = Connection(
      id: previous?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
      name: remark.isEmpty ? '-' : remark,
      region: region,
      endpoint: endpoint,
      customEndpoint: _custom,
      accessPath: accessPath,
      credentials: Credentials(_ak.trim(), _sk.trim(), _token.trim()),
      remember: _remember,
      autoLogin: _autoLogin,
      saved: [...?previous?.saved],
    );
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _connecting = true;
    });
    try {
      await widget.browser.connect(profile);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is StateError
            ? error.message.toString()
            : describeError(error);
        _connecting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_connecting,
    child: _WorkspaceDialog(
      id: 'ak-connection',
      title: widget.original == null ? 'AK 登录' : '编辑 AK 连接',
      width: 560,
      closeEnabled: !_connecting,
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
        child: ExcludeFocus(
          excluding: _connecting,
          child: IgnorePointer(
            ignoring: _connecting,
            child: Form(key: _form, child: _formFields(context)),
          ),
        ),
      ),
      footer: _actions(context),
    ),
  );

  Widget _formFields(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: _endpointSelector(context)),
          const SizedBox(width: 12),
          Expanded(
            child: _dialogField(
              context,
              '地域',
              _region,
              (value) => _region = value,
              hint: '例如 cn-beijing',
              validate: (value) =>
                  validRegion(value.trim()) ? null : '请输入地域 ID，例如 cn-beijing。',
            ),
          ),
          const SizedBox(width: 12),
          Padding(
            padding: const EdgeInsets.only(top: 15),
            child: _option('HTTPS 加密', _https, (value) => _https = value),
          ),
        ],
      ),
      if (_custom) ...[
        const SizedBox(height: 8),
        _dialogField(
          context,
          '自定义 Endpoint',
          _endpoint,
          (value) {
            _endpoint = value;
            final scheme = Uri.tryParse(value.trim())?.scheme;
            if (scheme == 'https' || scheme == 'http') {
              final https = scheme == 'https';
              if (_https != https) setState(() => _https = https);
            }
          },
          required: true,
          hint: '例如 tos-cn-beijing.ivolces.com',
          validate: (value) => _endpointError(value, _region),
        ),
      ],
      const SizedBox(height: 12),
      _dialogField(
        context,
        'Access Key ID',
        _ak,
        (value) => _ak = value,
        required: true,
        suggestions: false,
      ),
      const SizedBox(height: 8),
      _dialogField(
        context,
        'Secret Access Key',
        _sk,
        (value) => _sk = value,
        required: true,
        secret: true,
      ),
      const SizedBox(height: 8),
      _dialogField(
        context,
        'STS Token（可选）',
        _token,
        (value) => _token = value,
        secret: true,
      ),
      const SizedBox(height: 12),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: _dialogField(
              context,
              '访问路径（可选）',
              _path,
              (value) => _path = value,
              hint: 'tos://bucket/目录/',
              validate: (value) =>
                  value.trim().isEmpty ? null : _pathError(value),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _dialogField(
              context,
              '备注（可选）',
              _remark,
              (value) => _remark = value,
              validate: _remarkError,
            ),
          ),
        ],
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 14,
        children: [
          Tooltip(
            message: '启动时自动连接，需要记住密钥。',
            child: _option('自动登录', _autoLogin, (value) {
              _autoLogin = value;
              if (value) _remember = true;
            }),
          ),
          Tooltip(
            message: '使用 Windows 当前账户加密保存在本机。',
            child: _option('记住密钥', _remember, (value) {
              _remember = value;
              if (!value) _autoLogin = false;
            }),
          ),
        ],
      ),
    ],
  );

  Widget _endpointSelector(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final outline = _dialogBorder(context);
    const choices = {
      false: (title: '公有云', icon: Icons.cloud_outlined),
      true: (title: '自定义', icon: Icons.dns_outlined),
    };
    final current = choices[_custom]!;
    return _labeled(
      context,
      'Endpoint',
      MenuAnchor(
        childFocusNode: _endpointFocus,
        alignmentOffset: const Offset(0, 5),
        style: desktopMenuStyle(context),
        builder: (context, controller, _) => OutlinedButton(
          key: const Key('ak-endpoint-selector'),
          focusNode: _endpointFocus,
          onPressed: () =>
              controller.isOpen ? controller.close() : controller.open(),
          style: OutlinedButton.styleFrom(
            splashFactory: NoSplash.splashFactory,
            backgroundColor: _dialogFieldFill(theme),
            side: outline,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: const Size.fromHeight(36),
            textStyle: theme.textTheme.bodyMedium,
          ),
          child: Row(
            children: [
              Icon(current.icon, size: 16, color: colors.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(
                child: Text(current.title, overflow: TextOverflow.ellipsis),
              ),
              Icon(
                Icons.expand_more_rounded,
                size: 16,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
        menuChildren: [
          for (final choice in choices.entries)
            Semantics(
              selected: _custom == choice.key,
              child: MenuItemButton(
                autofocus: _custom == choice.key,
                onPressed: () => setState(() => _custom = choice.key),
                leadingIcon: Icon(choice.value.icon, size: 16),
                trailingIcon: SizedBox.square(
                  dimension: 16,
                  child: _custom == choice.key
                      ? Icon(
                          Icons.check_rounded,
                          size: 16,
                          color: colors.primary,
                        )
                      : null,
                ),
                style: desktopMenuItemStyle(
                  context,
                  selected: _custom == choice.key,
                ),
                child: Text(choice.value.title),
              ),
            ),
        ],
      ),
    );
  }

  Widget _actions(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: SelectableText(
                      error,
                      maxLines: 3,
                      style: TextStyle(color: colors.error, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    tooltip: '复制错误详情',
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: error)),
                    icon: const Icon(Icons.content_copy_rounded, size: 16),
                  ),
                ],
              ),
            ),
          Row(
            children: [
              TextButton.icon(
                onPressed: _connecting ? null : _useHistory,
                style: TextButton.styleFrom(
                  foregroundColor: colors.onSurfaceVariant,
                ),
                icon: const Icon(Icons.history_rounded, size: 16),
                label: const Text('历史会话'),
              ),
              const Spacer(),
              TextButton(
                onPressed: _connecting ? null : () => Navigator.pop(context),
                style: TextButton.styleFrom(
                  foregroundColor: colors.onSurfaceVariant,
                ),
                child: const Text('取消'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _connecting ? null : _submit,
                child: _connecting
                    ? const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox.square(
                            dimension: 13,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 8),
                          Text('连接中'),
                        ],
                      )
                    : const Text('保存并连接'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _option(String title, bool value, ValueChanged<bool> change) =>
      _dialogCheckOption(
        context,
        title,
        value,
        (next) => setState(() => change(next)),
      );
}

Widget _dialogCheckOption(
  BuildContext context,
  String title,
  bool value,
  ValueChanged<bool>? change,
) {
  final ink = Theme.of(context).colorScheme.onSurface;
  final VoidCallback? toggle = change == null ? null : () => change(!value);

  return MergeSemantics(
    child: InkWell(
      borderRadius: BorderRadius.circular(6),
      splashFactory: NoSplash.splashFactory,
      hoverColor: ink.withValues(alpha: 0.05),
      focusColor: ink.withValues(alpha: 0.09),
      highlightColor: ink.withValues(alpha: 0.08),
      onTap: toggle,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeFocus(
            child: IgnorePointer(
              child: Checkbox(
                value: value,
                onChanged: change == null
                    ? null
                    : (selected) {
                        if (selected != null) change(selected);
                      },
                overlayColor: const WidgetStatePropertyAll(Colors.transparent),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
          Text(title),
          const SizedBox(width: 6),
        ],
      ),
    ),
  );
}

BorderSide _dialogBorder(
  BuildContext context, {
  Color light = const Color(0xffbdc1c5),
  Color dark = const Color(0xff586169),
}) => BorderSide(
  color: Theme.of(context).brightness == Brightness.dark ? dark : light,
  width: 1 / MediaQuery.devicePixelRatioOf(context),
);

MenuStyle desktopMenuStyle(
  BuildContext context, {
  AlignmentGeometry alignment = AlignmentDirectional.bottomStart,
}) => MenuStyle(
  alignment: alignment,
  elevation: const WidgetStatePropertyAll(2),
  shadowColor: const WidgetStatePropertyAll(Color(0x1f000000)),
  backgroundColor: WidgetStatePropertyAll(
    Theme.of(context).colorScheme.surface,
  ),
  surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
  padding: const WidgetStatePropertyAll(EdgeInsets.all(5)),
  side: WidgetStatePropertyAll(_dialogBorder(context)),
  shape: const WidgetStatePropertyAll(
    RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(10))),
  ),
);

ButtonStyle desktopMenuItemStyle(
  BuildContext context, {
  bool selected = false,
}) {
  final theme = Theme.of(context);
  return MenuItemButton.styleFrom(
    textStyle: theme.textTheme.bodyMedium,
    foregroundColor: theme.colorScheme.onSurface,
    backgroundColor: selected ? theme.colorScheme.primaryContainer : null,
    minimumSize: const Size.fromHeight(34),
    padding: const EdgeInsets.symmetric(horizontal: 8),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(6)),
    ),
    splashFactory: NoSplash.splashFactory,
  );
}

Color _dialogFieldFill(ThemeData theme) => theme.brightness == Brightness.dark
    ? theme.colorScheme.surfaceContainerLow
    : const Color(0xfff7f8f8);

Widget _labeled(BuildContext context, String label, Widget input) {
  final theme = Theme.of(context);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ExcludeSemantics(
        child: Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      const SizedBox(height: 5),
      Semantics(label: label, child: input),
    ],
  );
}

Widget _dialogField(
  BuildContext context,
  String label,
  String initial,
  ValueChanged<String> onChanged, {
  bool secret = false,
  bool required = false,
  bool autofocus = false,
  bool suggestions = true,
  String? hint,
  String? suffix,
  TextInputType? keyboardType,
  String? Function(String)? validate,
}) {
  return _labeled(
    context,
    label,
    _field(
      label,
      initial,
      onChanged,
      key: ValueKey('dialog-field:$label'),
      padding: EdgeInsets.zero,
      autofocus: autofocus,
      keyboardType: keyboardType,
      secret: secret,
      suggestions: suggestions,
      required: required,
      style: Theme.of(context).textTheme.bodyMedium,
      decoration: _dialogInputDecoration(context, hint: hint, suffix: suffix),
      validate: validate,
    ),
  );
}

InputDecoration _dialogInputDecoration(
  BuildContext context, {
  String? hint,
  String? suffix,
}) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final outline = OutlineInputBorder(
    borderRadius: const BorderRadius.all(Radius.circular(8)),
    borderSide: _dialogBorder(context),
  );
  final invalid = outline.copyWith(
    borderSide: outline.borderSide.copyWith(color: colors.error),
  );
  return InputDecoration(
    hintText: hint,
    suffixText: suffix,
    hoverColor: colors.onSurface.withValues(alpha: 0.035),
    hintStyle: theme.textTheme.bodyMedium?.copyWith(
      color: colors.onSurfaceVariant,
    ),
    filled: true,
    fillColor: _dialogFieldFill(theme),
    border: outline,
    enabledBorder: outline,
    focusedBorder: outline.copyWith(
      borderSide: outline.borderSide.copyWith(color: colors.primary),
    ),
    errorBorder: invalid,
    focusedErrorBorder: invalid,
    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
  );
}

Widget _dialogTextBox(
  BuildContext context,
  String label,
  TextEditingController controller, {
  Key? key,
  bool autofocus = false,
  bool enabled = true,
  String? hint,
  String? Function(String?)? validate,
  ValueChanged<String>? onSubmitted,
}) => _labeled(
  context,
  label,
  TextFormField(
    key: key ?? ValueKey('dialog-field:$label'),
    controller: controller,
    autofocus: autofocus,
    enabled: enabled,
    autocorrect: false,
    enableSuggestions: false,
    style: Theme.of(context).textTheme.bodyMedium,
    decoration: _dialogInputDecoration(context, hint: hint),
    validator: validate,
    onFieldSubmitted: onSubmitted,
  ),
);

ButtonStyle desktopSegmentedStyle(BuildContext context) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  return SegmentedButton.styleFrom(
    textStyle: theme.textTheme.labelLarge?.copyWith(
      fontWeight: FontWeight.w600,
    ),
    foregroundColor: colors.onSurface,
    selectedForegroundColor: colors.onSurface,
    selectedBackgroundColor: colors.primaryContainer,
    minimumSize: const Size.fromHeight(32),
    padding: const EdgeInsets.symmetric(horizontal: 8),
    side: BorderSide(color: colors.outlineVariant),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(8)),
    ),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    splashFactory: NoSplash.splashFactory,
  );
}

Widget _dialogMessage(
  BuildContext context,
  String message, {
  bool error = false,
}) => SelectableText(
  message,
  style: Theme.of(context).textTheme.bodySmall?.copyWith(
    color: error
        ? Theme.of(context).colorScheme.error
        : Theme.of(context).colorScheme.onSurfaceVariant,
  ),
);

Future<Connection?> _connectionHistory(
  BuildContext context,
  BrowserController browser,
) => showDialog<Connection>(
  context: context,
  barrierColor: _dialogBarrier,
  builder: (context) => StatefulBuilder(
    builder: (context, setState) {
      final entries = browser.recentConnections;
      return _WorkspaceDialog(
        id: 'connection-history',
        title: '历史会话',
        width: 540,
        body: SizedBox(
          height: (entries.length * 72.0 + 12).clamp(112.0, 300.0),
          child: entries.isEmpty
              ? Center(
                  child: Text(
                    '还没有历史会话',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                  itemCount: entries.length,
                  separatorBuilder: (context, _) => _dialogRule(context),
                  itemBuilder: (context, index) => _historyRow(
                    context,
                    browser,
                    entries[index],
                    () => setState(() {}),
                  ),
                ),
        ),
        footer: _dialogFooter([
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ]),
      );
    },
  ),
);

Widget _historyRow(
  BuildContext context,
  BrowserController browser,
  Connection profile,
  VoidCallback refresh,
) {
  final theme = Theme.of(context);
  final ak = profile.accessKeyId;
  final keyLabel = ak.length > 4
      ? '••••${ak.substring(ak.length - 4)}'
      : '••••';
  final endpoint = profile.customEndpoint
      ? profile.endpoint
      : '公有云 · ${profile.region}';
  final details = [if (ak.isNotEmpty) 'AK $keyLabel', endpoint].join(' · ');
  final path = profile.accessPath;
  final menuStyle = desktopMenuItemStyle(context);

  Future<void> editRemark() async {
    final value = await askName(
      context,
      '编辑备注',
      profile.name == '-' ? '' : profile.name,
      label: '备注（可选）',
      validate: _remarkError,
    );
    if (!context.mounted || value == null) return;
    browser.renameHistory(profile, value.trim());
    refresh();
  }

  Future<void> removeHistory() async {
    final confirmed = await confirm(
      context,
      '删除历史会话？',
      '${profile.name} 将从历史会话中移除。',
      '删除',
    );
    if (!context.mounted || !confirmed) return;
    browser.removeHistory(profile);
    refresh();
  }

  return ListTile(
    title: Text(
      profile.name,
      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
      overflow: TextOverflow.ellipsis,
    ),
    subtitle: Text(
      path.isEmpty ? details : '$details\n$path',
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    ),
    contentPadding: const EdgeInsets.symmetric(horizontal: 7),
    minLeadingWidth: 18,
    horizontalTitleGap: 10,
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton(
          onPressed: () => Navigator.pop(context, profile),
          child: const Text('使用'),
        ),
        MenuAnchor(
          alignmentOffset: const Offset(0, 5),
          style: desktopMenuStyle(
            context,
            alignment: AlignmentDirectional.bottomEnd,
          ),
          builder: (context, controller, _) => IconButton(
            tooltip: '会话操作',
            icon: const Icon(Icons.more_horiz_rounded, size: 18),
            onPressed: () =>
                controller.isOpen ? controller.close() : controller.open(),
          ),
          menuChildren: [
            MenuItemButton(
              autofocus: true,
              style: menuStyle,
              leadingIcon: const Icon(Icons.edit_outlined, size: 16),
              onPressed: editRemark,
              child: const Text('编辑备注'),
            ),
            MenuItemButton(
              style: menuStyle,
              leadingIcon: const Icon(Icons.delete_outline_rounded, size: 16),
              onPressed: removeHistory,
              child: const Text('删除历史记录'),
            ),
          ],
        ),
      ],
    ),
    isThreeLine: path.isNotEmpty,
    leading: Tooltip(
      message: path.isEmpty ? '浏览存储桶' : path,
      child: Icon(
        path.isEmpty ? Icons.dns_outlined : Icons.folder_outlined,
        size: 18,
      ),
    ),
  );
}

String? _remarkError(String value) {
  final remark = value.trim();
  return remark.startsWith('-') || remark.runes.length > 30
      ? '备注最多 30 个字符，开头请使用短划线以外的字符。'
      : null;
}

String? _pathError(String value) {
  try {
    final parsed = parseTosAddress(value);
    if (parsed.key.isNotEmpty && !parsed.key.endsWith('/')) {
      return '授权目录请以 / 结尾。';
    }
    return null;
  } on FormatException catch (error) {
    return error.message.toString();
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
  var endpoint = connection.customEndpoint ? connection.endpoint : '';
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
                validate: _pathError,
              ),
              _field(
                '地域',
                region,
                (v) => region = v,
                validate: (v) =>
                    validRegion(v.trim()) ? null : '例如 cn-shanghai',
              ),
              _field(
                'Endpoint（可选）',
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
            final host =
                endpoint.trim().isEmpty && chosenRegion == connection.region
                ? connection.endpoint
                : endpointFor(
                    endpoint,
                    chosenRegion,
                    https: endpoint.trim().isEmpty ? connection.https : null,
                  );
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
  } on FormatException catch (error) {
    return error.message.toString();
  }
}

Widget _field(
  String label,
  String initial,
  ValueChanged<String> onChanged, {
  bool autofocus = false,
  bool secret = false,
  bool required = false,
  bool suggestions = true,
  String? Function(String)? validate,
  Key? key,
  EdgeInsetsGeometry padding = const EdgeInsets.only(bottom: 12),
  TextStyle? style,
  TextInputType? keyboardType,
  InputDecoration? decoration,
}) => Padding(
  padding: padding,
  child: TextFormField(
    key: key,
    initialValue: initial,
    style: style,
    keyboardType: keyboardType,
    onChanged: onChanged,
    autofocus: autofocus,
    obscureText: secret,
    obscuringCharacter: '·',
    autocorrect: suggestions && !secret,
    enableSuggestions: suggestions && !secret,
    decoration: decoration ?? InputDecoration(labelText: label),
    validator: (value) {
      final text = value ?? '';
      if (required && text.trim().isEmpty) return '请填写$label。';
      return validate?.call(text);
    },
  ),
);

Future<String?> askName(
  BuildContext context,
  String title,
  String initial, {
  String label = '名称',
  String? Function(String)? validate,
}) {
  final form = GlobalKey<FormState>();
  var value = initial;
  return showDialog<String>(
    context: context,
    barrierColor: _dialogBarrier,
    builder: (context) => _WorkspaceDialog(
      id: 'name-prompt',
      title: title,
      width: 400,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Form(
          key: form,
          child: _dialogField(
            context,
            label,
            value,
            (name) => value = name,
            required: validate == null,
            validate: validate,
            autofocus: true,
          ),
        ),
      ),
      footer: _dialogFooter([
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        const SizedBox(width: 8),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) Navigator.pop(context, value);
          },
          child: const Text('确定'),
        ),
      ]),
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
      barrierColor: _dialogBarrier,
      builder: (context) => _WorkspaceDialog(
        id: 'confirm-prompt',
        title: title,
        width: 420,
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SelectableText(message),
        ),
        footer: _dialogFooter([
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ]),
      ),
    ) ??
    false;
