import 'package:flutter_test/flutter_test.dart';
import 'package:modavd_fluent/domain/unity_refresh_state.dart';

void main() {
  const ready = {
    'index': 3,
    'available': true,
    'enabled': true,
    'target': 240,
    'state': 'ready',
  };
  test('requires available component, enabled setting and high refresh', () {
    expect(UnityRefreshState.read(ready, 3).canTest, isTrue);
    expect(
      UnityRefreshState.read({...ready, 'target': 60}, 3).canTest,
      isFalse,
    );
    expect(
      UnityRefreshState.read({...ready, 'enabled': false}, 3).canTest,
      isFalse,
    );
    expect(
      UnityRefreshState.read({...ready, 'available': false}, 3).canTest,
      isFalse,
    );
    expect(UnityRefreshState.read(ready, 4).canTest, isFalse);
  });
  test('only allows preparation if the engine advertises it', () {
    final missing = {...ready, 'available': false, 'state': 'unavailable'};
    expect(UnityRefreshState.read(missing, 3).canPrepare, isFalse);
    expect(
      UnityRefreshState.read({...missing, 'installable': true}, 3).canPrepare,
      isTrue,
    );
  });
  test('unknown and active states do not allow starting another test', () {
    expect(
      UnityRefreshState.read({...ready, 'state': 'testing'}, 3).canTest,
      isFalse,
    );
    expect(
      UnityRefreshState.read({...ready, 'state': 'unexpected'}, 3).canTest,
      isFalse,
    );
    expect(
      UnityRefreshState.read({...ready, 'state': 'observed'}, 3).status,
      UnityRefreshStatus.observed,
    );
  });
}
