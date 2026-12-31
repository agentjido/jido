# 15 AI Agents

These lessons add one model-backed feature at a time to the normal Agent
contract. All tests use deterministic offline inference. Lesson 15_16 also
has an optional local Ollama command.

1. [Basic Agent](15_01_basic_agent/README.md)
2. [Action and Flow tools](15_02_tool_flow/README.md)
3. [Structured output](15_03_structured_output/README.md)
4. [Limits and tool policy](15_04_controls/README.md)
5. [Streaming](15_05_streaming/README.md)
6. [Request contract](15_06_request_contract/README.md)
7. [Core composition](15_07_core_composition/README.md)
8. [Model defaults](15_08_model_helpers/README.md)
9. [JSON Agent](15_09_json_agent/README.md)
10. [Capability preflight](15_10_capability_preflight/README.md)
11. [Multimodal content](15_11_multimodal_content/README.md)
12. [Media operations](15_12_media_operations/README.md)
13. [Skills and ToolSources](15_13_skills_and_tool_sources/README.md), including
    the offline MCP boundary.
14. [Offline testing](15_14_offline_testing/README.md)
15. [Read a release note with an AI Agent](15_15_browser_release_notes/README.md)
16. [Local model Actions](15_16_local_model_actions/README.md).
17. [Send an approved Character profile](15_17_character/README.md)

To run a request offline in your own code, start with the client in
[Basic Agent](15_01_basic_agent/README.md). Tests 15_02 through 15_07
use Mimic and the [AIModel test helper](../../test/support/jido_examples/ai_model.ex)
to replace ReqLLM calls in this repository. Keep the Agent definitions.
Replace the test setup when you move them into an application.

```sh
mix test.examples examples/15_ai_agents --warnings-as-errors
```
