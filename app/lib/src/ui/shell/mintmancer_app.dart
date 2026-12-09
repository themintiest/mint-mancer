import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/ui/shell/engine_status_view.dart';

/// Root widget of the MintMancer App.
///
/// It owns [engineCubit]: it starts the Engine when shown, and stops it when
/// the App exits or this widget goes away.
class MintMancerApp extends StatefulWidget {
  const MintMancerApp({super.key, required this.engineCubit});

  final EngineCubit engineCubit;

  @override
  State<MintMancerApp> createState() => _MintMancerAppState();
}

class _MintMancerAppState extends State<MintMancerApp> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onExitRequested: _onExitRequested);
    unawaited(widget.engineCubit.start());
  }

  Future<AppExitResponse> _onExitRequested() async {
    await widget.engineCubit.close();
    return AppExitResponse.exit;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(widget.engineCubit.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: widget.engineCubit,
      child: const MaterialApp(
        title: 'MintMancer',
        home: Scaffold(body: EngineStatusView()),
      ),
    );
  }
}
