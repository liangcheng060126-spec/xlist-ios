import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:get/get.dart' hide Response;
import 'package:adaptive_dialog/adaptive_dialog.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

import 'package:xlist/common/index.dart';
import 'package:xlist/helper/index.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/services/index.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/repositorys/index.dart';
import 'package:xlist/database/entity/index.dart';
import 'package:xlist/helper/server_backup.dart';
import 'package:xlist/models/user.dart';

class ServerEditResult {
  const ServerEditResult(this.server, this.token, this.user);
  final ServerEntity server;
  final String token;
  final UserModel user;
}

class AddServerBottomSheet extends StatefulWidget {
  const AddServerBottomSheet({Key? key, this.server}) : super(key: key);
  final ServerEntity? server;

  @override
  _AddServerBottomSheetState createState() => _AddServerBottomSheetState();
}

class _AddServerBottomSheetState extends State<AddServerBottomSheet> {
  TextEditingController _urlController = TextEditingController();
  TextEditingController _usernameController = TextEditingController();
  TextEditingController _passwordController = TextEditingController();

  // 是否是有效的服务器地址
  bool _isUrlValid = false;
  ServerEntity? _server;
  List<ServerEntity> _serverList = [];
  bool _busy = false;
  String _testedToken = '';
  UserModel? _testedUser;
  bool _showPassword = false;
  final Dio _client = Dio(BaseOptions(
    connectTimeout: DioService.CONNECT_TIMEOUT,
    receiveTimeout: DioService.RECEIVE_TIMEOUT,
  ));

  @override
  void initState() {
    super.initState();
    final server = widget.server;
    if (server != null) {
      _urlController.text = server.url;
      _usernameController.text = server.username;
      _passwordController.text = server.password;
    }
    _getServerList(); // 获取服务器列表
  }

  // 获取服务器列表
  void _getServerList() async {
    _serverList = await DatabaseService.to.database.serverDao.findAllServer();
    if (mounted) setState(() {});
  }

  /// 测试匿名用户
  Future<bool> _testGuestUser({bool showToast = true}) async {
    String url = _urlController.text.trim();

    url = ServerBackup.normalizeUrl(url);

    // 判断是否是 http 或者 https 开头
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      SmartDialog.showToast('add_server_toast_url_invalid'.tr);
      return false;
    }

    // 获取匿名用户信息
    try {
      final response = await _client.get('$url/api/me');
      if (response.data['code'] == 200) {
        if (widget.server != null) {
          _testedUser = UserModel.fromJson(response.data['data']);
          if (_testedUser!.id == null) throw Exception('无法获取用户信息');
        }
        _isUrlValid = true;
        _server = ServerEntity(
            url: url, type: ServerType.ALIST, username: 'guest', password: '');
      } else {
        _isUrlValid = false;
      }
    } catch (e) {
      _isUrlValid = false;
    }

    if (mounted) setState(() {});
    if (showToast)
      _isUrlValid
          ? SmartDialog.showToast('add_server_toast_pass'.tr)
          : SmartDialog.showToast('add_server_toast_anonymous_fail'.tr);

    // 返回是否有效
    return _isUrlValid;
  }

  /// 测试服务器地址和用户名
  Future<bool> _testUrlAndUser({bool showToast = true}) async {
    _testedToken = '';
    _testedUser = null;
    _isUrlValid = false;
    try {
      String url = _urlController.text.trim();
      String username = _usernameController.text.trim();
      String password = _passwordController.text;

      // 检查是否填写完整
      if (url.isEmpty) {
        if (showToast) SmartDialog.showToast('add_server_toast_url_empty'.tr);
        return false;
      }

      // 如果没有填用户名
      if ((username.isEmpty || username == 'guest') && password.isEmpty) {
        return await _testGuestUser(showToast: showToast);
      }

      // 去除最后一个 /
      url = ServerBackup.normalizeUrl(url);

      // 判断是否是 http 或者 https 开头
      if (!url.startsWith('http://') && !url.startsWith('https://')) {
        SmartDialog.showToast('add_server_toast_url_invalid'.tr);
        return false;
      }

      // 登录测试
      final client = _client;
      Response response = await client.post(
        '${url}/api/auth/login',
        data: {'username': username, 'password': password},
      );

      // 2FA 验证
      if (response.data['code'] == 402) {
        SmartDialog.dismiss();
        final data = await showTextInputDialog(
          context: Get.context!,
          title: 'add_server_dialog_2fa_title'.tr,
          okLabel: 'confirm'.tr,
          cancelLabel: 'cancel'.tr,
          textFields: [
            DialogTextField(hintText: 'add_server_dialog_2fa_hint'.tr),
          ],
        );
        if (data == null || data.isEmpty) return false;
        if (data.first.isEmpty) return false;

        // 重新登录
        SmartDialog.showLoading();
        response = await client.post('${url}/api/auth/login', data: {
          'username': username,
          'password': password,
          'otp_code': data.first
        });

        // 2FA 验证失败
        if (response.data['code'] == 402) {
          throw Exception('add_server_toast_2fa_error'.tr);
        }
      }

      if (response.data['code'] != 200) {
        throw Exception(response.data['message']);
      }

      // 获取 token
      final token = response.data['data']['token'];
      if (token is! String || token.isEmpty) throw Exception('服务器未返回有效登录信息');
      _testedToken = token;
      if (widget.server != null) {
        final me = await client.get('$url/api/me',
            options: Options(headers: {'Authorization': token}));
        if (me.data['code'] != 200)
          throw Exception(me.data['message'] ?? '无法获取用户信息');
        _testedUser = UserModel.fromJson(me.data['data']);
        if (_testedUser!.id == null) throw Exception('无法获取用户信息');
      }

      // 如果是第一个服务器，保存 token
      if (widget.server == null && _serverList.isEmpty && !showToast) {
        Get.find<UserStorage>().token.val = token;
        Get.find<UserStorage>().serverUrl.val = url;

        // 获取用户信息
        final userInfo = await UserRepository.me();
        Get.find<UserStorage>().id.val = userInfo.id.toString();
      }

      _isUrlValid = true;
      _server = ServerEntity(
        url: url,
        type: ServerType.ALIST,
        username: username,
        password: password,
      );
    } catch (e) {
      final error = e.toString().replaceAll('DioError ', '');
      SmartDialog.showToast(error);
      _isUrlValid = false;
    }

    if (mounted) setState(() {});
    SmartDialog.dismiss();
    if (showToast)
      _isUrlValid
          ? SmartDialog.showToast('add_server_toast_pass'.tr)
          : SmartDialog.showToast('add_server_toast_url_user_invalid'.tr);

    // 返回是否有效
    return _isUrlValid;
  }

  /// 保存服务器信息
  void _saveServer() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final dao = DatabaseService.to.database.serverDao;
      if (widget.server != null) {
        final candidate = ServerEntity(
            id: widget.server!.id,
            url: ServerBackup.normalizeUrl(_urlController.text),
            type: widget.server!.type,
            username: _usernameController.text.trim().isEmpty &&
                    _passwordController.text.isEmpty
                ? 'guest'
                : _usernameController.text.trim(),
            password: _passwordController.text);
        final servers = await dao.findAllServer();
        if (servers.any((s) =>
            s.id != candidate.id &&
            ServerBackup.identity(s) == ServerBackup.identity(candidate))) {
          throw const FormatException('相同地址和账号的服务器已存在，请编辑已有记录');
        }
      }
      if (!mounted) return;
      SmartDialog.showLoading();
      if (!await _testUrlAndUser(showToast: false)) {
        SmartDialog.showToast(
            widget.server == null ? '连接验证失败，请检查地址、账号或密码' : '连接验证失败，原配置未修改');
        return;
      }
      if (!mounted) return;
      final original = widget.server;
      final saved = ServerEntity(
          id: original?.id,
          url: _server!.url,
          type: original?.type ?? _server!.type,
          username: _server!.username,
          password: _server!.password);
      if (original != null) {
        if (_testedUser == null) throw Exception('无法获取用户信息，请重试');
        if (await dao.updateServer(saved) != 1) throw Exception('服务器已被删除，无法保存');
        if (!mounted) return;
        Get.back(result: ServerEditResult(saved, _testedToken, _testedUser!));
      } else {
        final id = await dao.insertServer(saved);
        if (!mounted) return;
        Get.back(
            result: ServerEntity(
                id: id,
                url: saved.url,
                type: saved.type,
                username: saved.username,
                password: saved.password));
      }
      SmartDialog.showToast('toast_save_success'.tr);
    } on FormatException catch (e) {
      SmartDialog.showToast(e.message);
    } catch (_) {
      SmartDialog.showToast('保存失败，请检查连接后重试');
    } finally {
      SmartDialog.dismiss();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runTest() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _testUrlAndUser();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 构建导航栏
  @override
  void dispose() {
    _urlController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _client.close(force: true);
    super.dispose();
  }

  CupertinoNavigationBar _buildNavigationBar() {
    return CupertinoNavigationBar(
      backgroundColor: CommonUtils.backgroundColor,
      transitionBetweenRoutes: false,
      border: Border.all(width: 0, color: Colors.transparent),
      leading: CupertinoButton(
        padding: EdgeInsets.zero,
        alignment: Alignment.centerLeft,
        child: Text('close'.tr),
        onPressed: _busy ? null : () => Get.back(),
      ),
      middle: Text(widget.server == null ? 'add_server_title'.tr : '编辑服务器',
          style: Get.textTheme.titleMedium),
      trailing: CupertinoButton(
        padding: EdgeInsets.zero,
        alignment: Alignment.centerRight,
        child: Text('test'.tr),
        onPressed: _busy ? null : _runTest,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      navigationBar: _buildNavigationBar(),
      backgroundColor: CommonUtils.backgroundColor,
      child: AbsorbPointer(
          absorbing: _busy,
          child: SingleChildScrollView(
            child: Column(
              children: [
                CupertinoListSection.insetGrouped(
                  backgroundColor: CommonUtils.backgroundColor,
                  dividerMargin: 0.r,
                  additionalDividerMargin: CommonUtils.isPad ? 15 : 20.r,
                  hasLeading: false,
                  header: Container(
                    padding: EdgeInsets.symmetric(horizontal: 20.w),
                    child: Text(
                      'add_server_section_header'.tr,
                      style: Get.textTheme.bodySmall,
                    ),
                  ),
                  footer: Container(
                    padding: EdgeInsets.symmetric(horizontal: 20.w),
                    child: Text(
                      widget.server == null
                          ? 'add_server_section_footer'.tr
                          : '修改后会先验证连接，再保存。收藏、播放记录及目录密码保留。',
                      style: Get.textTheme.bodySmall,
                    ),
                  ),
                  children: [
                    TextFieldHelper.createCupertino(
                      controller: _urlController,
                      title: 'add_server_textfield_url'.tr,
                      placeholder: 'add_server_textfield_url_hint'.tr,
                      isRequired: true,
                      keyboardType: TextInputType.url,
                    ),
                    TextFieldHelper.createCupertino(
                      controller: _usernameController,
                      title: 'add_server_textfield_username'.tr,
                      placeholder: 'add_server_textfield_username_hint'.tr,
                    ),
                    TextFieldHelper.createCupertino(
                      controller: _passwordController,
                      keyboardType: TextInputType.visiblePassword,
                      obscureText: !_showPassword,
                      suffixIcon: IconButton(
                        tooltip: _showPassword ? '隐藏密码' : '显示密码',
                        icon: Icon(_showPassword
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined),
                        onPressed: () =>
                            setState(() => _showPassword = !_showPassword),
                      ),
                      title: 'add_server_textfield_password'.tr,
                      placeholder: 'add_server_textfield_password_hint'.tr,
                      padding: EdgeInsets.only(
                        left: CommonUtils.isPad ? 15 : 30.r,
                        right: CommonUtils.isPad ? 15 : 30.r,
                        top: CommonUtils.isPad ? 10 : 30.r,
                        bottom: CommonUtils.isPad ? 5 : 20.r,
                      ),
                    ),
                  ],
                ),
                Padding(
                  padding:
                      EdgeInsets.symmetric(horizontal: 100.r, vertical: 30.r),
                  child: ButtonHelper.createElevatedButton(
                    'save'.tr,
                    onPressed: _busy ? null : _saveServer,
                  ),
                ),
              ],
            ),
          )),
    );
  }
}
