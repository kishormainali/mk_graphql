import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:example/graphql/generated/anime.gql.dart';

part 'anime_details_state.freezed.dart';

@freezed
abstract class AnimeDetailsState with _$AnimeDetailsState {
  const factory AnimeDetailsState.initial() = _Initial;
  const factory AnimeDetailsState.loading() = _Loading;

  /// [problem] says why [media] couldn't be brought up to date.
  const factory AnimeDetailsState.success(
    GetAnimeDetailsMediaModel media, {
    String? problem,
  }) = _Success;
  const factory AnimeDetailsState.failure(String error) = _Failure;
}
