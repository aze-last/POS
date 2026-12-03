import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/services/sync_config_service.dart';
import '../../../data/services/sync_service.dart';
import '../../providers/sync_providers.dart';
import '../../theme/app_theme.dart';

/// Settings card managing runtime Laravel API URL, Sanctum auth, outbox status,
/// manual sync, and empty-server full data re-upload recovery.
class CloudSyncCard extends ConsumerWidget {
  const CloudSyncCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final syncState = ref.watch(syncStateProvider);
    final hasServer =
        syncState.apiBaseUrl != null && syncState.apiBaseUrl!.isNotEmpty;
    final hasAccount =
        syncState.userEmail != null && syncState.userEmail!.isNotEmpty;
    final isSyncing = syncState.status == SyncStatus.syncing;

    final String statusText;
    if (!hasServer) {
      statusText = 'Offline only. Sync server not configured.';
    } else if (syncState.needsServerRelink) {
      statusText =
          'Server changed or wiped. Sign in and re-upload your local data.';
    } else if (!hasAccount) {
      statusText = 'Server: ${syncState.apiBaseUrl} · Sign in required';
    } else if (isSyncing) {
      statusText = 'Synchronizing data...';
    } else if (syncState.lastSyncedAt != null) {
      statusText =
          'Last synced: ${syncState.lastSyncedAt!.toLocal().toString().substring(0, 16)} (${syncState.userEmail})';
    } else {
      statusText = 'Ready to sync (${syncState.userEmail})';
    }

    final Color badgeColor = syncState.needsServerRelink
        ? AppTheme.warningAmber
        : syncState.isConfigured
        ? AppTheme.accentGreen
        : AppTheme.textSecondary;

    final IconData badgeIcon = syncState.needsServerRelink
        ? Icons.cloud_sync_rounded
        : syncState.isConfigured
        ? Icons.cloud_done_rounded
        : Icons.cloud_off_rounded;

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppTheme.borderSubtle, width: 1.5),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(badgeIcon, color: badgeColor, size: 24),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Multi-Device Sync',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        statusText,
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            if (syncState.pendingOutboxCount > 0) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: AppTheme.warningAmber.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${syncState.pendingOutboxCount} pending ${syncState.pendingOutboxCount == 1 ? 'change' : 'changes'} queued offline',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primaryDark,
                  ),
                ),
              ),
            ],

            if (syncState.errorMessage != null &&
                syncState.errorMessage!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                syncState.errorMessage!,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.dangerColor,
                ),
              ),
            ],

            const SizedBox(height: 16),

            // Server URL button (always runtime-editable without reinstalling APK)
            OutlinedButton.icon(
              icon: const Icon(Icons.dns_outlined, size: 18),
              label: Text(
                hasServer ? 'Change Server URL' : 'Configure Sync Server',
              ),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: isSyncing
                  ? null
                  : () => _showServerUrlDialog(
                      context,
                      ref,
                      syncState.apiBaseUrl,
                    ),
            ),

            if (hasServer && (!hasAccount || syncState.needsServerRelink)) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.login_rounded, size: 18),
                      label: const Text('Sign In'),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.primaryDark,
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: isSyncing
                          ? null
                          : () => _showAuthDialog(
                              context,
                              ref,
                              isRegister: false,
                            ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.person_add_outlined, size: 18),
                      label: const Text('Create Account'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: isSyncing
                          ? null
                          : () =>
                                _showAuthDialog(context, ref, isRegister: true),
                    ),
                  ),
                ],
              ),
            ],

            if (hasServer && hasAccount) ...[
              const SizedBox(height: 10),
              FilledButton.icon(
                icon: isSyncing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.sync_rounded, size: 20),
                label: Text(isSyncing ? 'Syncing with server...' : 'Sync Now'),
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.primaryDark,
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: isSyncing
                    ? null
                    : () async {
                        await ref.read(syncStateProvider.notifier).syncNow();
                        final current = ref.read(syncStateProvider);
                        if (!context.mounted) return;
                        if (current.status == SyncStatus.success) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Multi-device sync completed successfully!',
                              ),
                              backgroundColor: AppTheme.accentGreen,
                            ),
                          );
                        } else if (current.status == SyncStatus.error ||
                            current.status == SyncStatus.needsRelink) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Sync failed: ${current.errorMessage ?? "Network error"}',
                              ),
                              backgroundColor: AppTheme.dangerColor,
                            ),
                          );
                        }
                      },
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                      label: const Text('Re-upload All Data'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: isSyncing
                          ? null
                          : () => _confirmAndReupload(context, ref),
                    ),
                  ),
                  const SizedBox(width: 10),
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(84, 48),
                    ),
                    onPressed: isSyncing
                        ? null
                        : () => ref.read(syncStateProvider.notifier).logout(),
                    child: const Text('Sign Out'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _showServerUrlDialog(
    BuildContext context,
    WidgetRef ref,
    String? currentUrl,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _ServerUrlDialog(initialUrl: currentUrl),
    );
    if (saved == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Sync server connected and saved.'),
          backgroundColor: AppTheme.accentGreen,
        ),
      );
    }
  }

  Future<void> _showAuthDialog(
    BuildContext context,
    WidgetRef ref, {
    required bool isRegister,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _AuthDialog(isRegister: isRegister),
    );
  }

  Future<void> _confirmAndReupload(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Re-upload All Local Data?'),
        content: const Text(
          'This uploads every local product, supplier batch, sale, audit edit, '
          'expense, payout, and setting on this device to your signed-in server '
          'account. Use this after setting up a new or wiped backend server.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Upload All'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final result = await ref
        .read(syncStateProvider.notifier)
        .reuploadAllLocalData();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result.status == SyncStatus.success
              ? 'All local records uploaded to server.'
              : 'Upload incomplete: ${result.errorMessage ?? "Network error"}',
        ),
        backgroundColor: result.status == SyncStatus.success
            ? AppTheme.accentGreen
            : AppTheme.dangerColor,
      ),
    );
  }
}

class _ServerUrlDialog extends ConsumerStatefulWidget {
  final String? initialUrl;

  const _ServerUrlDialog({this.initialUrl});

  @override
  ConsumerState<_ServerUrlDialog> createState() => _ServerUrlDialogState();
}

class _ServerUrlDialogState extends ConsumerState<_ServerUrlDialog> {
  late final TextEditingController _controller;
  String? _errorMsg;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialUrl ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Sync Server URL'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Enter your Laravel API server URL (HTTPS). You can change this anytime without reinstalling.',
            style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('sync_url_field'),
            controller: _controller,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'API Base URL',
              hintText: 'https://pos-api.example.com',
              border: const OutlineInputBorder(),
              errorText: _errorMsg,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _testing ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _testing ? null : _onSubmit,
          child: _testing
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Test & Save'),
        ),
      ],
    );
  }

  Future<void> _onSubmit() async {
    final raw = _controller.text;
    final validationErr = SyncConfigService.validateApiBaseUrl(raw);
    if (validationErr != null) {
      setState(() => _errorMsg = validationErr);
      return;
    }
    setState(() {
      _testing = true;
      _errorMsg = null;
    });
    try {
      await ref.read(syncStateProvider.notifier).configureServerUrl(raw);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _errorMsg = e.toString();
      });
    }
  }
}

class _AuthDialog extends ConsumerStatefulWidget {
  final bool isRegister;

  const _AuthDialog({required this.isRegister});

  @override
  ConsumerState<_AuthDialog> createState() => _AuthDialogState();
}

class _AuthDialogState extends ConsumerState<_AuthDialog> {
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _inviteCtrl = TextEditingController();
  String? _errorMsg;
  bool _submitting = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    _inviteCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.isRegister ? 'Create Sync Account' : 'Sign In to Sync',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Your local stall records stay safe on this device.',
              style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 12),
            if (widget.isRegister) ...[
              TextField(
                key: const Key('sync_name_field'),
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              key: const Key('sync_email_field'),
              controller: _emailCtrl,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Email',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('sync_password_field'),
              controller: _passCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Password',
                border: OutlineInputBorder(),
              ),
            ),
            if (widget.isRegister) ...[
              const SizedBox(height: 10),
              TextField(
                key: const Key('sync_invite_field'),
                controller: _inviteCtrl,
                decoration: const InputDecoration(
                  labelText: 'Invite Code (optional)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
            if (_errorMsg != null) ...[
              const SizedBox(height: 10),
              Text(
                _errorMsg!,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.dangerColor,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submitting ? null : _onSubmit,
          child: _submitting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Text(widget.isRegister ? 'Create Account' : 'Sign In'),
        ),
      ],
    );
  }

  Future<void> _onSubmit() async {
    if (_emailCtrl.text.trim().isEmpty ||
        _passCtrl.text.isEmpty ||
        (widget.isRegister && _nameCtrl.text.trim().isEmpty)) {
      setState(() => _errorMsg = 'Please fill all required fields.');
      return;
    }
    setState(() {
      _submitting = true;
      _errorMsg = null;
    });
    try {
      final notifier = ref.read(syncStateProvider.notifier);
      if (widget.isRegister) {
        await notifier.register(
          name: _nameCtrl.text.trim(),
          email: _emailCtrl.text.trim(),
          password: _passCtrl.text,
          inviteCode: _inviteCtrl.text.trim(),
        );
      } else {
        await notifier.login(
          email: _emailCtrl.text.trim(),
          password: _passCtrl.text,
        );
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorMsg = e.toString();
      });
    }
  }
}
