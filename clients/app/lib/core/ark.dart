part of 'glm.dart';

typedef _Json = Map<String, dynamic>;

/// 仅匹配方舟的指定地址，其他供应商继续使用原有的 Chat Completions。
enum _ArkApi {
  messages('/v1/messages'),
  responses('/responses');

  const _ArkApi(this.path);
  final String path;

  static _ArkApi? detect(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri?.host != 'ark.cn-beijing.volces.com') return null;
    return switch (uri!.path.replaceFirst(RegExp(r'/+$'), '')) {
      '/api/compatible' => messages,
      '/api/v3' => responses,
      _ => null,
    };
  }

  _Json request(
    String model,
    List<ChatMessage> history,
    List<ToolDef> tools, {
    required bool stream,
  }) {
    final body = <String, dynamic>{'model': model, 'stream': stream};
    if (this == responses) {
      return {
        ...body,
        'store': false,
        'input': [
          for (final m in history)
            if (m.role == 'tool')
              {
                'type': 'function_call_output',
                'call_id': m.toolCallId,
                'output': m.content,
              }
            else ...[
              if (m.content?.isNotEmpty == true)
                {'role': m.role, 'content': m.content},
              for (final t in m.toolCalls ?? const <ToolCall>[])
                {
                  'type': 'function_call',
                  'call_id': t.id,
                  'name': t.name,
                  'arguments': t.arguments,
                },
            ],
        ],
        if (tools.isNotEmpty)
          'tools': [
            for (final t in tools)
              {
                'type': 'function',
                'name': t.name,
                'description': t.description,
                'parameters': t.parameters,
              },
          ],
      };
    }

    final system = <String>[];
    final turns = <_Json>[];
    for (final m in history) {
      if (m.role == 'system') {
        system.add(m.content!);
        continue;
      }
      // 并行工具的结果必须放在紧随 tool_use 的同一条用户消息中。
      final role = m.role == 'tool' ? 'user' : m.role;
      if (turns.isEmpty || turns.last['role'] != role) {
        turns.add({'role': role, 'content': <_Json>[]});
      }
      final blocks = turns.last['content'] as List<_Json>;
      if (m.role == 'tool') {
        blocks.add({
          'type': 'tool_result',
          'tool_use_id': m.toolCallId,
          'content': m.content,
        });
      } else {
        if (m.content?.isNotEmpty == true) {
          blocks.add({'type': 'text', 'text': m.content});
        }
        for (final t in m.toolCalls ?? const <ToolCall>[]) {
          blocks.add({
            'type': 'tool_use',
            'id': t.id,
            'name': t.name,
            'input': jsonDecode(t.arguments),
          });
        }
      }
    }
    return {
      ...body,
      'max_tokens': 8192,
      if (system.isNotEmpty) 'system': system.join('\n\n'),
      'messages': turns,
      if (tools.isNotEmpty)
        'tools': [
          for (final t in tools)
            {
              'name': t.name,
              'description': t.description,
              'input_schema': t.parameters,
            },
        ],
    };
  }

  String readText(_Json data) {
    if (this == messages) {
      return [
        for (final block in data['content'])
          if (block['type'] == 'text') block['text'],
      ].join();
    }
    return [
      for (final item in data['output'])
        if (item['type'] == 'message')
          for (final block in item['content'])
            if (block['type'] == 'output_text') block['text'],
    ].join();
  }

  Future<ChatResult> readStream(
    ResponseBody body,
    StreamHandlers handlers,
  ) async {
    final text = StringBuffer();
    final reasoning = StringBuffer();
    final calls = <int, _ToolAcc>{};
    final usage = <String, dynamic>{};
    var finished = false;
    final lines = utf8.decoder
        .bind(body.stream)
        .transform(const LineSplitter());
    await for (final line in lines) {
      if (!line.startsWith('data:')) continue;
      final payload = line.substring(5).trim();
      if (payload.isEmpty || payload == '[DONE]') continue;
      final event = jsonDecode(payload) as _Json;
      final delta = event['delta'];
      String? token;
      String? thought;
      switch (event['type']) {
        case 'error':
        case 'response.failed':
        case 'response.incomplete':
          final detail = event['response'] ?? event;
          throw StateError(
            detail['error']?['message'] ??
                detail['incomplete_details']?['reason'] ??
                event['message'] ??
                '方舟请求未完成',
          );
        case 'message_start':
          usage.addAll(event['message']['usage'] ?? const <String, dynamic>{});
        case 'content_block_start':
          final block = event['content_block'];
          if (block['type'] == 'tool_use') {
            calls[event['index']] = _ToolAcc()
              ..id = block['id']
              ..name = block['name'];
          }
        case 'content_block_delta':
          token = delta['text'];
          thought = delta['thinking'];
          if (delta['type'] == 'input_json_delta') {
            calls[event['index']]!.args += delta['partial_json'] as String;
          }
        case 'message_delta':
          if (delta['stop_reason'] == 'max_tokens') {
            throw StateError('方舟回复达到长度上限');
          }
          if (event['usage'] != null) usage.addAll(event['usage']);
        case 'message_stop':
          finished = true;
        case 'response.output_text.delta':
          token = delta;
        case 'response.reasoning_summary_text.delta':
        case 'response.reasoning_text.delta':
          thought = delta;
        case 'response.completed':
          // 终态包含完整参数，避免把增量和最终值重复拼接。
          final response = event['response'];
          for (final item in response['output']) {
            if (item['type'] == 'function_call') {
              calls[calls.length] = _ToolAcc()
                ..id = item['call_id']
                ..name = item['name']
                ..args = item['arguments'];
            }
          }
          if (text.isEmpty) token = readText(response);
          if (response['usage'] != null) usage.addAll(response['usage']);
          finished = true;
      }
      if (token != null && token.isNotEmpty) {
        text.write(token);
        handlers.onToken?.call(token);
      }
      if (thought != null) {
        reasoning.write(thought);
        handlers.onReasoning?.call(thought);
      }
      if (finished) break;
    }
    if (!finished) throw StateError('方舟响应流提前中断');
    final int input = usage['input_tokens'] ?? 0;
    final int output = usage['output_tokens'] ?? 0;
    return ChatResult(
      text: text.toString(),
      reasoning: reasoning.toString(),
      toolCalls: [
        for (final t in calls.values)
          ToolCall(
            id: t.id,
            name: t.name,
            arguments: t.args.isEmpty ? '{}' : t.args,
          ),
      ],
      usage: usage.isEmpty
          ? null
          : Usage(
              promptTokens: input,
              completionTokens: output,
              totalTokens: usage['total_tokens'] ?? input + output,
              cachedTokens:
                  usage['input_tokens_details']?['cached_tokens'] ??
                  usage['cache_read_input_tokens'] ??
                  0,
            ),
    );
  }
}
