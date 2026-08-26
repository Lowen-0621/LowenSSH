import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/config.dart';
import 'package:lowenssh/core/crypto.dart';

void main() {
  group('Config 序列化', () {
    setUp(() => setCryptoKeyForTesting('config-test-key'));

    test('Host toJson/fromJson 往返', () {
      const h = Host(
        id: 'abc-123',
        alias: 'web01',
        host: '10.0.1.21',
        port: 2222,
        user: 'deploy',
        passwordEnc: 'ENCRYPTED==',
        hostKeyType: 'ssh-ed25519',
        hostKeyFingerprint: 'SHA256:trusted',
      );
      final round = Host.fromJson(h.toJson());
      expect(round.id, h.id);
      expect(round.alias, h.alias);
      expect(round.host, h.host);
      expect(round.port, h.port);
      expect(round.user, h.user);
      expect(round.passwordEnc, h.passwordEnc);
      expect(round.hostKeyType, h.hostKeyType);
      expect(round.hostKeyFingerprint, h.hostKeyFingerprint);
    });

    test('Host 默认值：port 22 / user root', () {
      final h = Host.fromJson({'id': 'x', 'host': '1.2.3.4'});
      expect(h.port, 22);
      expect(h.user, 'root');
      expect(h.passwordEnc, isNull);
    });

    test('无密码主机 toJson 不含 passwordEnc 字段', () {
      const h = Host(id: 'x', host: '1.2.3.4');
      expect(h.toJson().containsKey('passwordEnc'), false);
    });

    test('LlmConfig 缺字段回退默认 GLM', () {
      final c = LlmConfig.fromJson({});
      expect(c.baseURL, contains('bigmodel.cn'));
      expect(c.model, 'glm-4.6');
      expect(c.apiKey, '');
    });

    test('LlmConfig copyWith 只改指定字段', () {
      const c = LlmConfig(baseURL: 'u', apiKey: 'k', model: 'm');
      final c2 = c.copyWith(apiKey: 'new');
      expect(c2.baseURL, 'u');
      expect(c2.apiKey, 'new');
      expect(c2.model, 'm');
    });

    test('LlmProvider API Key 加密序列化且不写明文', () {
      const provider = LlmProvider(
        id: 'test',
        name: 'Test',
        baseURL: 'https://example.com/v1',
        apiKey: 'secret-api-key',
        model: 'test-model',
      );
      final json = provider.toJson();
      expect(json.containsKey('apiKey'), false);
      expect(json['apiKeyEnc'], startsWith('v2:'));

      final round = LlmProvider.fromJson(json);
      expect(round.apiKey, 'secret-api-key');
    });

    test('环境变量注入的 GLM API Key 不会随其他配置落盘', () {
      final cfg = AppConfig(
        hosts: const [],
        keys: const [],
        clusters: const [],
        providers: defaultProviders
            .map(
              (provider) => provider.id == 'glm'
                  ? provider.copyWith(apiKey: 'environment-secret')
                  : provider,
            )
            .toList(),
        activeProviderId: 'glm',
      );

      final json = configJsonForPersistence(
        cfg,
        environmentGlmApiKey: 'environment-secret',
      );
      final providers = (json['providers'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      final glm = providers.singleWhere((provider) => provider['id'] == 'glm');
      expect(glm.containsKey('apiKey'), false);
      expect(glm.containsKey('apiKeyEnc'), false);
    });
  });
}
