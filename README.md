# Datacircle tools for MacPaw's OpenAI Swift package

Find the best GTM APIs. We benchmark all the GTM APIs and we put the results on our website: https://datacircle.dev

This Swift package gives [MacPaw's OpenAI package](https://github.com/MacPaw/OpenAI) four function tools on Datacircle's open API, https://api.datacircle.dev/v1. You need no key and no account.

| Tool | What the tool gives | Call |
| --- | --- | --- |
| `datacircle_list_apis` | Every GTM API on Datacircle, with the API's slug, number of plans, number of providers and best plan | `GET /apis` |
| `datacircle_best_plans` | One API's plans, sorted by score out of 100, best first. Each plan comes with a rank and a price per 1,000 calls | `GET /apis/{slug}/best` |
| `datacircle_search_plans` | Plans that match a provider or plan name, on all APIs or on one API. Sort by score, provider or price | `GET /plans` |
| `datacircle_provider` | The APIs a provider sells, and the provider's rank on each API | `GET /providers/{slug}` |

## Install

Add the package to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/waynehamadi/macpaw-openai-datacircle.git", from: "0.1.0"),
],
targets: [
    .target(name: "YourApp", dependencies: [
        .product(name: "DatacircleOpenAI", package: "macpaw-openai-datacircle"),
    ]),
]
```

In Xcode, choose File > Add Package Dependencies and enter `https://github.com/waynehamadi/macpaw-openai-datacircle.git`.

The package works with MacPaw's OpenAI 0.4.5 and later, on Apple platforms and on Linux.

## Chat Completions

`chatTools` gives the four tools for a `ChatQuery`'s `tools`. `toolMessages(for:)` runs the tool calls of the model's message and gives the tool messages that answer them.

```swift
import DatacircleOpenAI
import OpenAI

let openAI = OpenAI(apiToken: "YOUR_TOKEN")
let datacircle = DatacircleTools()

var messages: [ChatQuery.ChatCompletionMessageParam] = [
    .user(.init(content: .string("Find the 3 best providers for the email-finder API."))),
]
while true {
    let query = ChatQuery(messages: messages, model: "gpt-5.5", tools: datacircle.chatTools)
    let message = try await openAI.chats(query: query).choices[0].message
    messages.append(.assistant(.init(content: message.content.map { .textContent($0) }, toolCalls: message.toolCalls)))
    if message.toolCalls?.isEmpty ?? true {
        print(message.content ?? "")
        break
    }
    messages += await datacircle.toolMessages(for: message)
}
```

Your own tools can go in the same query: `datacircle.chatTools + yourTools`. `toolMessages(for:)` gives nothing for a call of another tool, so you run that call yourself. `toolMessage(for:)` runs one call and gives `nil` for a call of another tool. `handles(_:)` tells you the same before a call. For a streamed reply, put each tool call together from the reply's pieces as a `ToolCallParam(id:function:)`. Then give that call to `toolMessage(for:)`.

## Responses API

`responseTools` gives the four tools for a `CreateModelResponseQuery`'s `tools`. `outputs(for:)` runs the function calls of a response and gives a `function_call_output` item for each one.

```swift
var query = CreateModelResponseQuery(
    input: .textInput("Find the 3 best providers for the email-finder API."),
    model: "gpt-5.5",
    tools: datacircle.responseTools
)
while true {
    let response = try await openAI.responses.createResponse(query: query)
    let outputs = await datacircle.outputs(for: response.output)
    if outputs.isEmpty {
        for case .outputMessage(let message) in response.output {
            for case .outputTextContent(let part) in message.content {
                print(part.text)
            }
        }
        break
    }
    query = CreateModelResponseQuery(
        input: .inputItemList(outputs),
        model: "gpt-5.5",
        previousResponseId: response.id,
        tools: datacircle.responseTools
    )
}
```

`outputs(for:)` gives nothing for a call of another function, so you run those yourself. `output(for:)` runs one call. For a server that keeps no responses, send the whole conversation each time: each call as `.item(.functionToolCall(call))`, then the call's output. In OpenAI releases before 0.5.0, a text part's case is `.OutputTextContent`.

## Call a tool yourself

```swift
let json = try await DatacircleTools().run(DatacircleTools.bestPlansName, arguments: #"{"slug":"email-finder","limit":3}"#)
```

Each tool gives back a JSON object. Each plan comes with a rank, provider, plan, score, price per 1,000 (`perThousand`, in dollars) and a page on datacircle.dev. That page lists every field. The slug parameters also take an API's or a provider's name.

Sometimes the API gives no data, like for an unknown slug. Then the tool message and the output give the model `{"error": "..."}`. The error holds the API's own words and what to send instead, so the model can call again. A network failure is given the same way. `run` throws both as a `DatacircleError`.

`DatacircleTools(session:)` sets the `URLSession` the tools use (a timeout, a proxy).

## Network

Each tool call makes HTTPS GET requests to https://api.datacircle.dev/v1 and nothing else. A request holds only the tool's own arguments: no key, no config, nothing from your chats. The API takes up to 60 calls a minute from one IP address. The tool waits once, for a minute at most, when the API asks the tool to wait. The package depends only on MacPaw's OpenAI package, and stores nothing.

## Links

- Datacircle: https://datacircle.dev
- The API: https://datacircle.dev/api
- The API's spec: https://api.datacircle.dev/v1/openapi.json
- What each key means: https://datacircle.dev/fields

MIT license.
