import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';
import 'package:mk_graphql/mk_graphql.dart';
import 'package:example/graphql/generated/anime.gql.dart';

import '../../shared/load_problem.dart';
import 'anime_details_state.dart';

export 'anime_details_state.dart';

@injectable
class AnimeDetailsCubit extends Cubit<AnimeDetailsState> {
  final GraphQLClient _client;

  AnimeDetailsCubit(this._client) : super(const AnimeDetailsState.initial());

  /// Shows the saved copy at once if there is one, then brings it up to date.
  Future<void> load(int id) {
    emit(const AnimeDetailsState.loading());
    return _fetch(id, FetchPolicy.cacheFirst);
  }

  /// Keeps what is on screen until the new details are here.
  Future<void> refetch(int id) => _fetch(id, FetchPolicy.networkOnly);

  /// `client.request` reports a stale read twice: the cached data, then the
  /// network's answer or the reason there is none.
  Future<void> _fetch(int id, FetchPolicy policy) async {
    final request = GetAnimeDetailsReq(
      variables: GetAnimeDetailsVars(id: id),
      fetchPolicy: policy,
    );
    await for (final response in _client.request(request)) {
      if (isClosed) return;
      final media = response.data?.media;
      if (media != null) {
        emit(AnimeDetailsState.success(media));
        continue;
      }
      final problem = problemText(response.linkException);
      emit(
        state.maybeWhen(
          success: (shown, _) =>
              AnimeDetailsState.success(shown, problem: problem),
          orElse: () => AnimeDetailsState.failure(problem),
        ),
      );
    }
  }
}
