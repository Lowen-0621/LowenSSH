import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/config.dart';
import 'package:lowenssh/core/glm.dart';

class _MockAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  String reply = '';

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      reply,
      200,
      headers: {
        'content-type': [
          options.data['stream'] ? 'text/event-stream' : 'application/json',
        ],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  final history = [ChatMessage.system('系统'), ChatMessage.user('查询')];
  const tools = [
    ToolDef(name: 'check', description: '查询', parameters: {'type': 'object'}),
  ];

  for (final messages in [true, false]) {
    final id = messages ? 'ark-messages' : 'ark-responses';
    final cfg = AppConfig(hosts: const [], activeProviderId: id).llm;
    test('$id 鉴权、流式工具调用、结果回传和摘要', () async {
      final adapter = _MockAdapter();
      final client = GlmClient(
        cfg.copyWith(apiKey: 'ark-test', baseURL: '${cfg.baseURL}/'),
        adapter: adapter,
      );
      adapter.reply = messages
          ? r'''
data: {"type":"message_start","message":{"usage":{"input_tokens":4}}}

data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"查"}}

data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"a","name":"check","input":{}}}

data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{"}}

data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"}"}}

data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":2}}

data: {"type":"message_stop"}

'''
          : r'''
data: {"type":"response.output_text.delta","delta":"查"}

data: {"type":"response.completed","response":{"output":[{"type":"message","content":[{"type":"output_text","text":"查"}]},{"type":"function_call","id":"fc_1","call_id":"a","name":"check","arguments":"{}"}],"usage":{"input_tokens":4,"output_tokens":2}}}

''';
      final tokens = <String>[];
      final result = await client.stream(
        history,
        tools,
        StreamHandlers(onToken: tokens.add),
      );
      final req = adapter.requests.single;
      expect(
        req.uri.toString(),
        messages
            ? 'https://ark.cn-beijing.volces.com/api/compatible/v1/messages'
            : 'https://ark.cn-beijing.volces.com/api/v3/responses',
      );
      expect(req.headers['Authorization'], messages ? null : 'Bearer ark-test');
      expect(req.headers['x-api-key'], messages ? 'ark-test' : null);
      expect(req.data['model'], 'ep-20261216160224-fpd9g');
      expect(
        req.data['tools'].single[messages ? 'input_schema' : 'parameters'],
        tools.single.parameters,
      );
      expect(tokens, ['查']);
      expect(result.text, '查');
      expect(result.usage?.totalTokens, 6);
      final call = result.toolCalls.single;
      expect(call.id, 'a');
      expect(call.name, 'check');
      expect(jsonDecode(call.arguments), isEmpty);
      adapter.reply = messages
          ? '{"content":[{"type":"text","text":"完成"}]}'
          : '{"output":[{"type":"message","content":[{"type":"output_text","text":"完成"}]}]}';
      expect(
        await client.complete([
          ...history,
          ChatMessage.assistant(result.text, toolCalls: result.toolCalls),
          ChatMessage.tool(call.id, '正常'),
        ]),
        '完成',
      );
      final body = adapter.requests.last.data;
      if (messages) {
        expect(body['system'], '系统');
        expect(body['messages'].last['content'].single, {
          'type': 'tool_result',
          'tool_use_id': 'a',
          'content': '正常',
        });
      } else {
        expect(body['input'].last, {
          'type': 'function_call_output',
          'call_id': 'a',
          'output': '正常',
        });
      }
    });
    test('$id 流意外中断时不得执行未完成的调用', () async {
      final adapter = _MockAdapter()..reply = 'data: {"type":"ping"}\n\n';
      await expectLater(
        GlmClient(
          cfg,
          adapter: adapter,
        ).stream(history, tools, const StreamHandlers()),
        throwsStateError,
      );
    });
  }
  test('其他供应商保留原协议', () async {
    final adapter = _MockAdapter()
      ..reply = '{"choices":[{"message":{"content":"完成"}}]}';
    final client = GlmClient(
      defaultProviders.first.toLlmConfig(),
      adapter: adapter,
    );
    expect(await client.complete(history), '完成');
    expect(adapter.requests.single.uri.path, '/api/paas/v4/chat/completions');
  });
}
