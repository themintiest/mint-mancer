import 'package:flutter/material.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/engine_service.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/ui/shell/mintmancer_app.dart';

void main() {
  runApp(
    MintMancerApp(engineCubit: EngineCubit(EngineService(startEngineProcess))),
  );
}
