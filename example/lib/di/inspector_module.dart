import 'package:flutter/foundation.dart';
import 'package:injectable/injectable.dart';
import 'package:mk_graphql_inspector/mk_graphql_inspector.dart';

/// Wires the traffic inspector for the demo.
///
/// The flag defaults to OFF, mirroring production: in a real app it would be
/// fed from remote config per user (see docs/mk_graphql_inspector/feature-flags.md).
/// Here the "How it works" page toggles it by hand.
@module
abstract class InspectorModule {
  @lazySingleton
  ValueNotifier<bool> provideInspectorFlag() => ValueNotifier<bool>(false);

  @lazySingleton
  MkGraphQLInspector provideInspector(ValueNotifier<bool> flag) =>
      MkGraphQLInspector(enabled: flag, endpoint: inspectorEndpoint);
}

/// The AniList endpoint, shared by the client and the inspector's cURL export.
const inspectorEndpoint = 'https://graphql.anilist.co';
