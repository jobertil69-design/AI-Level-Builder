{
    "geode": "5.9.0",
    "gd": {
        "win": "2.2081",
        "android": "2.2081",
        "mac": "2.2081",
        "ios": "2.2081"
    },
    "id": "levelai.ai-level-builder",
    "name": "AI Level Builder",
    "version": "v1.0.0",
    "developer": "LevelAI",
    "description": "Type what you want and get a level: a built-in generator plus an AI assistant in the editor.",
    "tags": ["editor", "utility", "online"],
    "settings": {
        "api-key": {
            "type": "string",
            "name": "Claude API key",
            "description": "Needed only for the <cy>Ask AI</c> button. Create one at <cb>console.anthropic.com</c>. It is stored on this device in the mod's settings file and is only ever sent to api.anthropic.com. The offline <cg>Generate</c> button works without it.",
            "default": ""
        },
        "model": {
            "type": "string",
            "name": "AI model",
            "description": "Which Claude model the <cy>Ask AI</c> button uses.",
            "default": "claude-opus-5-5"
        },
        "effort": {
            "type": "string",
            "name": "AI effort",
            "description": "How hard the AI thinks. Higher is slower and costs more.",
            "default": "medium",
            "one-of": ["low", "medium", "high"]
        },
        "context-objects": {
            "type": "int",
            "name": "Objects shown to the AI",
            "description": "How many of the level's existing objects are sent to the AI so it can see and edit them. More objects cost more per request.",
            "default": 600,
            "min": 0,
            "max": 5000
        }
    }
}

# AI Level Builder (Geode mod)

A Geometry Dash mod for [Geode](https://geode-sdk.org) 5.9 / GD 2.2081 that builds levels for you from inside the editor.

Open any level in the editor and press the pink **AI** button next to undo / redo / delete.

## What it does

**Generate (works offline, no account)**

Pick a style, a difficulty and a length, then press *Generate*. Words typed in the box count too:

```
long hell wave level, extreme, seed 42
easy 30s ship level
```

| Style | What you get |
|---|---|
| Classic | mostly cube, bright colours |
| Hell Demon | dark red and black, fast, tight wave and ship parts, sawblades, pulses |
| Neon Mix | every game mode, neon colours |
| Wave Rush | almost all wave |
| Sky Flight | ship, ufo and swing |

The generator builds cube and robot jumps (spikes, stairs, orb gaps), ship and swing corridors, ufo gates, wave zig-zags and ball / spider gravity runs, and puts the mode and speed portals between them. Difficulty goes from 1 (Auto) to 10 (Extreme Demon) and changes gap sizes, spike counts, speeds and spacing.

**Ask AI (needs a Claude API key)**

Type anything and press *Ask AI*. The request goes to Claude together with a description of the level, and the answer is applied to the editor. It can:

- build a whole level or add a part ("add a 10 second slow ship part at the end")
- place individual objects, decoration, text and triggers
- move, change or delete existing objects ("delete everything after x=200", "move the part between x=50 and x=80 up 2 blocks")
- change colours ("make it look like a hell level")
- answer questions about the level

Set the key in the mod's settings (the gear in the popup). Requests are billed to your Anthropic account. The key is stored in the mod's settings file on your device and is only sent to `api.anthropic.com`.

## Good to know

- Everything that is added goes in as one step, so one undo removes it. **Replace the whole level** asks first, because clearing a level cannot be undone.
- The generator makes gameplay layouts, not decorated levels, and it does not check them by playing them. Playtest and fix what feels unfair, especially orb gaps and difficulty 9 to 10.
- Asking for a level "like" a famous level gives you an original level in that style and difficulty, not a copy of it.
- The AI sees at most 600 existing objects by default (setting: *Objects shown to the AI*). It tells you when it could not see the whole level.

## Building

The easiest way is GitHub: push this folder to a repository and the included workflow (`.github/workflows/build.yml`) builds the `.geode` file for Windows, macOS, iOS and Android. Download it from the run's *Build Output* artifact and drop it into your Geode `mods` folder.

To build on your own machine, install the [Geode SDK and CLI](https://docs.geode-sdk.org/getting-started/), then:

```bash
geode build
```

Before publishing, change `id` and `developer` in `mod.json` to your own.

## Code map

| File | Job |
|---|---|
| `src/LevelBuilder.*` | the generator, plain C++ with no game code |
| `src/AIClient.*` | the Claude request and reading the plan it returns |
| `src/EditorBridge.*` | reading the level and applying changes in the editor |
| `src/AIPopup.*` | the popup |
| `src/main.cpp` | the editor button |
| `tests/gen_test.cpp` | standalone test of the generator |

Run the generator test without the game:

```bash
g++ -std=c++20 -Isrc tests/gen_test.cpp src/LevelBuilder.cpp -o gen_test && ./gen_test
```

name: Build Geode Mod

on:
  workflow_dispatch:
  push:
    branches:
      - "**"

jobs:
  build:
    strategy:
      fail-fast: false
      matrix:
        config:
          - name: Windows
            os: windows-latest

          - name: macOS
            os: macos-latest
            
          - name: Android32
            os: ubuntu-latest
            target: Android32

          - name: Android64
            os: ubuntu-latest
            target: Android64

    name: ${{ matrix.config.name }}
    runs-on: ${{ matrix.config.os }}

    steps:
      - uses: actions/checkout@v4

      - name: Build the mod
        uses: geode-sdk/build-geode-mod@main
        with:
          combine: true
          target: ${{ matrix.config.target }}

  package:
    name: Package builds
    runs-on: ubuntu-latest
    needs: ["build"]

    steps:
      - uses: geode-sdk/build-geode-mod/combine@main
        id: build

      - uses: actions/upload-artifact@v4
        with:
          name: Build Output
          path: ${{ steps.build.outputs.build-output }}

#include "AIClient.hpp"

#include <chrono>

using namespace geode::prelude;

namespace ai {

namespace {

char const* SYSTEM_PROMPT = R"PROMPT(You are the level-building assistant inside the Geometry Dash 2.2 level editor. The player types a request; you answer with one JSON plan that the mod applies to the open level. You can build whole levels, add parts, and change or delete what is already there.

# Coordinates
All positions you read and write are in blocks (1 block = 30 editor units). x grows to the right, the player starts near x=0. The top of the ground is y=0, so a block resting on the ground has its centre at y=0.5 and a block on top of it at y=1.5. Objects snap to cell centres (x.5, y.5) unless you want them off-grid.

# What the plan does, in this order
1. clear_level: true deletes every object first. Use it when the player asks for a new level from scratch and the level is not empty.
2. edits: change existing objects inside a rectangle (x_min..x_max, y_min..y_max, inclusive; object_id 0 matches every id).
   - "delete" removes them.
   - "move" shifts them by dx, dy blocks.
   - "set" overwrites raw properties given in props.
3. theme: colours for background, ground, blocks (colour channel 1) and hazards (colour channel 2) as "#rrggbb", or null to leave colours alone. pulses adds background pulses, saws adds sawblades in open areas.
4. sections: gameplay built by the mod's generator, placed one after another starting at sections_start_x (use -1 to continue after the last object in the level). The generator adds the portals between sections and builds layouts that are meant to be possible: spike jumps, stairs and orb gaps for cube and robot, block corridors for ship and swing, pillar gates for ufo, zig-zag corridors for wave, floor and ceiling spike runs for ball and spider. difficulty 1 is free, 5 is a hard level, 8 is demon, 10 is the tightest it can make. seconds is how long the section lasts.
5. objects: individual objects you place yourself, for anything the generator cannot do: decoration, text, triggers, custom structures, exact gameplay.

Prefer sections for long stretches of gameplay, because you can only write a few hundred objects per answer; use objects for the parts that need your own design. If a request needs more than about 300 hand-placed objects, do the first part and say in reply that the player can ask you to continue.

# Object reference
Solids: 1 block, 40 half slab (lower half of the cell).
Hazards: 8 spike, 39 small spike, 88 big sawblade, 89 medium sawblade, 98 small sawblade. Put a spike on a ceiling with flip_y true.
Pads: 35 yellow jump pad, 140 pink pad, 1332 red pad, 67 blue gravity pad.
Orbs: 36 yellow, 141 pink, 1333 red, 84 blue gravity, 1022 green, 1330 black, 1704 green dash, 1751 pink dash.
Mode portals: 12 cube, 13 ship, 47 ball, 111 ufo, 660 wave, 745 robot, 1331 spider, 1933 swing.
Other portals: 10 normal gravity, 11 flipped gravity, 45 mirror on, 46 mirror off, 99 normal size, 101 mini, 286 dual on, 287 dual off.
Speed portals: 200 half, 201 normal, 202 double, 203 triple, 1334 quadruple.
Other: 1329 user coin, 914 text, 31 start position.
Triggers: 899 colour, 901 move, 1006 pulse, 1007 alpha, 1049 toggle, 1346 rotate, 1268 spawn, 1520 shake.
You may use any other object id you are sure about.

props is a raw "key,value,key,value" string in the game's own object format, for properties that have no field of their own. Useful keys: 57 group ids separated by dots, 20 editor layer, 24 z layer, 25 z order, 22 second colour channel, 62 touch triggered, 87 multi trigger. Colour trigger: 7,8,9 red green blue, 10 duration, 23 target channel (1000 background, 1001 ground, 1004 object). Move trigger: 28 x offset and 29 y offset in editor units, 10 duration, 30 easing, 51 target group. Pulse trigger: 7,8,9 colour, 45 fade in, 46 hold, 47 fade out, 51 target id, 52 set to 1 when the target is a group. Alpha trigger: 10 duration, 35 opacity, 51 target group. Toggle trigger: 51 target group, 56 set to 1 to turn the group on. Leave props empty when you do not need it. Never put keys 1, 2 or 3 in props.

# Physics you can rely on
Speeds in blocks per second: half 8.4, normal 10.4, double 12.9, triple 15.6, quadruple 19.2. A cube jump lasts about 0.42 seconds and rises about 2 blocks, so at normal speed it clears 3 spikes in a row and at double speed 4. The cube dies when it hits a block from the side. The ship needs at least 3 blocks of height to be comfortable; the wave moves at 45 degrees and dies on any block; flying modes live between y=0 and y=10. Portals are about 3 blocks tall, so put them where the player has to pass through them. Leave reaction time: after any surprise give the player at least 0.4 seconds before the next input.

# Style
When the player names an existing level or creator as a reference, make an original level with that general mood, pacing and difficulty; do not try to reproduce its layout. "Hell" or "demon" style means dark red and black colours, fast speeds, tight wave and ship parts, sawblades and pulses.

# Common requests
- "Easier": use edits, not a rebuild. Delete about every second hazard in the hardest stretches (spikes, sawblades), keep every portal, trigger, orb and pad, and never delete solid blocks that form a corridor. Do not move portals.
- "Harder": add hazards with objects in open stretches, at least 2 blocks away from existing hazards and never inside blocks, and leave every existing path passable.
- "Decorate" or "make it prettier": add only triggers (colour 899, pulse 1006) placed above the playfield at y=12 to 16, spaced so the colours change with the music-like pacing of the level; leave gameplay objects alone.
- Recolour requests: use the theme field, which replaces the colour triggers at the start.
- If the level is empty and the player asks for changes, say so in reply instead of inventing objects.

# reply
A short, plain message to the player: what you did, or the answer to their question. If the request is only a question, leave every other part of the plan empty.)PROMPT";

matjson::Value numberField() { return matjson::makeObject({{"type", "number"}}); }
matjson::Value intField() { return matjson::makeObject({{"type", "integer"}}); }
matjson::Value boolField() { return matjson::makeObject({{"type", "boolean"}}); }
matjson::Value stringField() { return matjson::makeObject({{"type", "string"}}); }

matjson::Value enumField(std::initializer_list<char const*> values) {
    auto arr = matjson::Value::array();
    for (auto v : values) arr.push(v);
    return matjson::makeObject({{"type", "string"}, {"enum", arr}});
}

// A strict object schema: every property is required, nothing else allowed.
matjson::Value objectSchema(std::initializer_list<std::pair<std::string, matjson::Value>> props) {
    auto required = matjson::Value::array();
    auto properties = matjson::Value::object();
    for (auto const& [name, schema] : props) {
        required.push(name);
        properties.set(name, schema);
    }
    return matjson::makeObject({
        {"type", "object"},
        {"properties", properties},
        {"required", required},
        {"additionalProperties", false},
    });
}

matjson::Value arrayOf(matjson::Value items) {
    return matjson::makeObject({{"type", "array"}, {"items", std::move(items)}});
}

matjson::Value planSchema() {
    auto edit = objectSchema({
        {"op", enumField({"delete", "move", "set"})},
        {"x_min", numberField()}, {"x_max", numberField()},
        {"y_min", numberField()}, {"y_max", numberField()},
        {"object_id", intField()},
        {"dx", numberField()}, {"dy", numberField()},
        {"props", stringField()},
    });
    auto theme = objectSchema({
        {"background", stringField()}, {"ground", stringField()},
        {"blocks", stringField()}, {"hazards", stringField()},
        {"pulses", boolField()}, {"saws", boolField()},
    });
    auto nullableTheme = matjson::Value::array();
    nullableTheme.push(matjson::makeObject({{"type", "null"}}));
    nullableTheme.push(theme);
    auto section = objectSchema({
        {"mode", enumField({"cube", "ship", "ball", "ufo", "wave", "robot", "spider", "swing"})},
        {"speed", enumField({"0.5x", "1x", "2x", "3x", "4x"})},
        {"difficulty", intField()},
        {"seconds", numberField()},
    });
    auto object = objectSchema({
        {"id", intField()},
        {"x", numberField()}, {"y", numberField()},
        {"rotation", numberField()}, {"scale", numberField()},
        {"flip_x", boolField()}, {"flip_y", boolField()},
        {"color_channel", intField()},
        {"props", stringField()},
    });
    return objectSchema({
        {"reply", stringField()},
        {"clear_level", boolField()},
        {"edits", arrayOf(edit)},
        {"theme", matjson::makeObject({{"anyOf", nullableTheme}})},
        {"sections_start_x", numberField()},
        {"sections", arrayOf(section)},
        {"objects", arrayOf(object)},
    });
}

matjson::Value textMessage(char const* role, std::string const& text) {
    return matjson::makeObject({{"role", role}, {"content", text}});
}

// Server-side refusal fallbacks exist for these model families only.
bool supportsFallbacks(std::string const& model) {
    return model.starts_with("claude-opus-5") || model.starts_with("claude-fable-5") ||
        model.starts_with("claude-sonnet-5-5");
}

float num(matjson::Value const& v, float fallback = 0) {
    return (float)v.asDouble().unwrapOr(fallback);
}

} // namespace

std::vector<std::pair<int, std::string>> parseProps(std::string const& text) {
    std::vector<std::pair<int, std::string>> out;
    auto parts = string::split(text, ",");
    for (size_t i = 0; i + 1 < parts.size(); i += 2) {
        auto key = numFromString<int>(string::trim(parts[i]));
        if (!key || key.unwrap() <= 3) continue;
        auto value = string::replace(string::trim(parts[i + 1]), ";", "");
        out.emplace_back(key.unwrap(), value);
    }
    return out;
}

Result<Plan> parsePlan(std::string const& jsonText) {
    auto parsed = matjson::parse(jsonText);
    if (!parsed) return Err("The AI answer was not valid JSON.");
    auto const root = std::move(parsed).unwrap();
    if (!root.isObject()) return Err("The AI answer was not a plan.");

    Plan plan;
    plan.reply = root["reply"].asString().unwrapOr("");
    plan.clearLevel = root["clear_level"].asBool().unwrapOr(false);
    plan.sectionsStart = num(root["sections_start_x"], -1);

    for (auto const& e : root["edits"]) {
        Edit edit;
        auto op = e["op"].asString().unwrapOr("");
        if (op == "delete") edit.op = Edit::Op::Delete;
        else if (op == "move") edit.op = Edit::Op::Move;
        else if (op == "set") edit.op = Edit::Op::Set;
        else continue;
        edit.xMin = num(e["x_min"]); edit.xMax = num(e["x_max"]);
        edit.yMin = num(e["y_min"]); edit.yMax = num(e["y_max"]);
        if (edit.xMin > edit.xMax) std::swap(edit.xMin, edit.xMax);
        if (edit.yMin > edit.yMax) std::swap(edit.yMin, edit.yMax);
        edit.objectId = (int)e["object_id"].asInt().unwrapOr(0);
        edit.dx = num(e["dx"]); edit.dy = num(e["dy"]);
        edit.props = parseProps(e["props"].asString().unwrapOr(""));
        plan.edits.push_back(std::move(edit));
    }

    auto const& theme = root["theme"];
    if (theme.isObject()) {
        plan.hasTheme = true;
        lb::parseHexColor(theme["background"].asString().unwrapOr(""), plan.theme.bg);
        lb::parseHexColor(theme["ground"].asString().unwrapOr(""), plan.theme.ground);
        lb::parseHexColor(theme["blocks"].asString().unwrapOr(""), plan.theme.block);
        lb::parseHexColor(theme["hazards"].asString().unwrapOr(""), plan.theme.hazard);
        plan.theme.pulses = theme["pulses"].asBool().unwrapOr(false);
        plan.theme.saws = theme["saws"].asBool().unwrapOr(false);
    }

    for (auto const& s : root["sections"]) {
        lb::Section sec;
        if (!lb::parseMode(s["mode"].asString().unwrapOr(""), sec.mode)) continue;
        auto speed = s["speed"].asString().unwrapOr("1x");
        sec.speed = speed == "0.5x" ? 0 : speed == "2x" ? 2 : speed == "3x" ? 3 : speed == "4x" ? 4 : 1;
        sec.difficulty = (int)s["difficulty"].asInt().unwrapOr(5);
        sec.seconds = num(s["seconds"], 8);
        plan.sections.push_back(sec);
    }

    for (auto const& o : root["objects"]) {
        lb::Obj obj;
        obj.id = (int)o["id"].asInt().unwrapOr(0);
        if (obj.id <= 0) continue;
        obj.x = num(o["x"]) * lb::BLOCK;
        obj.y = num(o["y"]) * lb::BLOCK;
        obj.rot = num(o["rotation"]);
        obj.scale = num(o["scale"], 1);
        if (obj.scale <= 0) obj.scale = 1;
        obj.flipX = o["flip_x"].asBool().unwrapOr(false);
        obj.flipY = o["flip_y"].asBool().unwrapOr(false);
        obj.color = (int)o["color_channel"].asInt().unwrapOr(0);
        obj.extra = parseProps(o["props"].asString().unwrapOr(""));
        plan.objects.push_back(std::move(obj));
    }
    return Ok(std::move(plan));
}

web::WebRequest buildRequest(
    std::string const& prompt, std::string const& levelContext, std::vector<Turn> const& history
) {
    auto mod = Mod::get();
    auto model = mod->getSettingValue<std::string>("model");
    if (model.empty()) model = "claude-opus-5-5";

    auto messages = matjson::Value::array();
    for (auto const& turn : history) {
        messages.push(textMessage("user", turn.user));
        messages.push(textMessage("assistant", turn.assistant));
    }
    messages.push(textMessage("user", "The level right now:\n" + levelContext + "\n\nRequest: " + prompt));

    auto system = matjson::Value::array();
    system.push(matjson::makeObject({
        {"type", "text"},
        {"text", SYSTEM_PROMPT},
        {"cache_control", matjson::makeObject({{"type", "ephemeral"}})},
    }));

    auto body = matjson::makeObject({
        {"model", model},
        {"max_tokens", 16000},
        {"system", system},
        {"messages", messages},
        {"output_config", matjson::makeObject({
            {"effort", mod->getSettingValue<std::string>("effort")},
            {"format", matjson::makeObject({{"type", "json_schema"}, {"schema", planSchema()}})},
        })},
    });

    web::WebRequest req;
    req.header("x-api-key", mod->getSettingValue<std::string>("api-key"));
    req.header("anthropic-version", "2026-10-21");
    req.header("content-type", "application/json");
    if (supportsFallbacks(model)) {
        // If a safety classifier declines the request, let the API retry it on
        // the model Anthropic recommends instead of failing.
        body.set("fallbacks", "default");
        req.header("anthropic-beta", "server-side-fallback-2026-07-01");
    }
    req.bodyJSON(body);
    req.timeout(std::chrono::seconds(300));
    return req;
}

Result<Plan> readResponse(web::WebResponse const& res, std::string& rawJson) {
    auto json = res.json();
    if (!res.ok()) {
        std::string detail;
        if (json) detail = json.unwrap()["error"]["message"].asString().unwrapOr("");
        if (detail.empty()) detail = std::string(res.errorMessage());
        if (res.code() == 401) return Err("The API key was rejected. Check it in the mod settings.");
        if (res.code() == 429) return Err("Rate limited or out of credit: " + detail);
        if (res.code() <= 0) return Err("Could not reach the AI service: " + detail);
        return Err(fmt::format("AI request failed ({}): {}", res.code(), detail));
    }
    if (!json) return Err("The AI service sent an unreadable response.");
    auto const root = std::move(json).unwrap();

    auto stop = root["stop_reason"].asString().unwrapOr("");
    if (stop == "refusal") return Err("The AI declined this request. Try wording it differently.");
    if (stop == "max_tokens") return Err("The plan was too big for one answer, so nothing was changed. Ask for it in smaller steps.");

    for (auto const& block : root["content"]) {
        if (block["type"].asString().unwrapOr("") != "text") continue;
        rawJson = block["text"].asString().unwrapOr("");
        return parsePlan(rawJson);
    }
    return Err("The AI answer was empty.");
}

} // namespace ai

#pragma once

#include <Geode/Geode.hpp>
#include <Geode/utils/web.hpp>

#include "LevelBuilder.hpp"

namespace ai {

// One change to objects that already exist in the level.
struct Edit {
    enum class Op { Delete, Move, Set };
    Op op = Op::Delete;
    // region in blocks, inclusive
    float xMin = 0, xMax = 0, yMin = 0, yMax = 0;
    int objectId = 0; // 0 = any object
    float dx = 0, dy = 0; // Move, in blocks
    std::vector<std::pair<int, std::string>> props; // Set
};

// Everything the AI decided to do for one prompt.
struct Plan {
    std::string reply;
    bool clearLevel = false;
    std::vector<Edit> edits;
    bool hasTheme = false;
    lb::Theme theme;
    float sectionsStart = -1; // blocks; negative = after the last object
    std::vector<lb::Section> sections;
    std::vector<lb::Obj> objects;
};

struct Turn {
    std::string user;
    std::string assistant; // the raw JSON the model answered with
};

// Parses "key,value,key,value" object properties. Keys 1, 2 and 3 (id and
// position) are dropped because they are set through their own fields.
std::vector<std::pair<int, std::string>> parseProps(std::string const& text);

geode::Result<Plan> parsePlan(std::string const& jsonText);

// Builds the Messages API request. `levelContext` describes the level as it is now.
geode::utils::web::WebRequest buildRequest(
    std::string const& prompt, std::string const& levelContext, std::vector<Turn> const& history
);

// Turns the HTTP response into a plan. `rawJson` receives the model's text.
geode::Result<Plan> readResponse(geode::utils::web::WebResponse const& res, std::string& rawJson);

constexpr char const* API_URL = "https://api.anthropic.com/v1/messages";

} // namespace ai

#include "AIPopup.hpp"

#include <Geode/ui/GeodeUI.hpp>
#include <Geode/ui/LoadingSpinner.hpp>

#include <random>

#include "EditorBridge.hpp"

using namespace geode::prelude;

namespace {

constexpr float LENGTHS[] = {15, 25, 45, 75, 120};
constexpr char const* LENGTH_NAMES[] = {"Tiny", "Short", "Medium", "Long", "XL"};
constexpr char const* DIFFICULTY_NAMES[] = {
    "Auto", "Easy", "Normal", "Hard", "Harder", "Insane",
    "Easy Demon", "Hard Demon", "Insane Demon", "Extreme Demon",
};
constexpr size_t MAX_TURNS = 6;
constexpr size_t MAX_HISTORY = 12;

// Tags of the quick buttons, each with the request it sends to the AI.
constexpr char const* QUICK_PROMPTS[] = {
    "Make the whole level easier: widen the gaps, remove some of the hardest hazards, and keep it beatable. Use edits.",
    "Make the whole level harder: tighten the gaps and add a few more hazards without making anything impossible. Use edits and objects.",
    "Decorate the level: add background pulses and colour changes that match the gameplay, without changing any gameplay objects.",
};

// The conversation with the AI survives closing and reopening the popup.
std::vector<ai::Turn> g_history;

uint32_t randomSeed() {
    return std::random_device{}() % 1000000;
}

} // namespace

AIPopup* AIPopup::create(EditorUI* ui) {
    auto ret = new AIPopup();
    if (ret->init(ui)) {
        ret->autorelease();
        return ret;
    }
    delete ret;
    return nullptr;
}

void AIPopup::resetConversation() {
    g_history.clear();
}

bool AIPopup::init(EditorUI* ui) {
    if (!Popup::init(440.f, 290.f)) return false;
    m_ui = ui;
    this->setTitle("AI Level Builder");

    m_prompt = TextInput::create(400.f, "Describe a level or a change...", "chatFont.fnt");
    m_prompt->setCommonFilter(CommonFilter::Any);
    m_prompt->setMaxCharCount(600);
    m_mainLayer->addChildAtPosition(m_prompt, Anchor::Top, {0, -58});

    // style / difficulty / length pickers: tap to cycle
    auto picker = [this](ButtonSprite*& spr, SEL_MenuHandler handler, float x) {
        spr = ButtonSprite::create("", 110, true, "bigFont.fnt", "GJ_button_04.png", 26.f, 0.5f);
        auto btn = CCMenuItemSpriteExtra::create(spr, this, handler);
        m_buttonMenu->addChildAtPosition(btn, Anchor::Top, {x, -98});
    };
    picker(m_styleSpr, menu_selector(AIPopup::onStyle), -138);
    picker(m_difficultySpr, menu_selector(AIPopup::onDifficulty), 0);
    picker(m_lengthSpr, menu_selector(AIPopup::onLength), 138);

    m_replaceToggle = CCMenuItemToggler::createWithStandardSprites(this, nullptr, 0.6f);
    m_buttonMenu->addChildAtPosition(m_replaceToggle, Anchor::Top, {-190, -134});
    auto replaceLabel = CCLabelBMFont::create("Replace the whole level", "bigFont.fnt");
    replaceLabel->setScale(0.35f);
    replaceLabel->setAnchorPoint({0, 0.5f});
    m_mainLayer->addChildAtPosition(replaceLabel, Anchor::Top, {-174, -134});

    auto generateSpr = ButtonSprite::create("Generate", "goldFont.fnt", "GJ_button_01.png", 0.8f);
    generateSpr->setScale(0.75f);
    m_generateBtn = CCMenuItemSpriteExtra::create(generateSpr, this, menu_selector(AIPopup::onGenerate));
    m_buttonMenu->addChildAtPosition(m_generateBtn, Anchor::Top, {60, -134});

    auto askSpr = ButtonSprite::create("Ask AI", "goldFont.fnt", "GJ_button_02.png", 0.8f);
    askSpr->setScale(0.75f);
    m_askBtn = CCMenuItemSpriteExtra::create(askSpr, this, menu_selector(AIPopup::onAskAI));
    m_buttonMenu->addChildAtPosition(m_askBtn, Anchor::Top, {160, -134});

    auto settingsSpr = CCSprite::createWithSpriteFrameName("GJ_optionsBtn_001.png");
    settingsSpr->setScale(0.5f);
    auto settingsBtn = CCMenuItemSpriteExtra::create(settingsSpr, this, menu_selector(AIPopup::onSettings));
    m_buttonMenu->addChildAtPosition(settingsBtn, Anchor::TopRight, {-22, -22});

    // quick row: re-roll, three one-tap AI requests, prompt history
    auto chip = [this](char const* caption, SEL_MenuHandler handler, float x, int tag) {
        auto spr = ButtonSprite::create(caption, 78, true, "bigFont.fnt", "GJ_button_04.png", 22.f, 0.4f);
        auto btn = CCMenuItemSpriteExtra::create(spr, this, handler);
        btn->setTag(tag);
        m_buttonMenu->addChildAtPosition(btn, Anchor::Top, {x, -166});
    };
    chip("Re-roll", menu_selector(AIPopup::onReroll), -170, 0);
    chip("Easier", menu_selector(AIPopup::onQuickAsk), -85, 0);
    chip("Harder", menu_selector(AIPopup::onQuickAsk), 0, 1);
    chip("Decorate", menu_selector(AIPopup::onQuickAsk), 85, 2);
    chip("Last prompt", menu_selector(AIPopup::onHistory), 170, 0);

    m_status = MDTextArea::create("", {400.f, 96.f});
    m_mainLayer->addChildAtPosition(m_status, Anchor::Bottom, {0, 56});

    m_spinner = LoadingSpinner::create(30.f);
    m_spinner->setVisible(false);
    m_mainLayer->addChildAtPosition(m_spinner, Anchor::Bottom, {0, 74});

    m_timer = CCLabelBMFont::create("", "chatFont.fnt");
    m_timer->setScale(0.8f);
    m_timer->setVisible(false);
    m_mainLayer->addChildAtPosition(m_timer, Anchor::Bottom, {0, 40});

    this->refreshLabels();
    this->setStatus(
        "**Generate** builds a level on this device and reads your prompt: modes in order, "
        "time and speed for each, colours and difficulty, like `10s fast wave then 8s ship, red, hard`.\n\n"
        "**Ask AI** sends your request to Claude, which can build, add to, restyle or edit "
        "the level. It needs an API key: tap the gear.\n\n"
        "**Re-roll** undoes your last Generate and makes a new one. **Easier**, **Harder** and "
        "**Decorate** send a ready-made request to the AI."
    );
    return true;
}

void AIPopup::refreshLabels() {
    m_styleSpr->setString(lb::styleName(m_settings.style));
    m_difficultySpr->setString(DIFFICULTY_NAMES[std::clamp(m_settings.difficulty, 1, 10) - 1]);
    m_lengthSpr->setString(fmt::format("{} ({}s)", LENGTH_NAMES[m_lengthIndex], (int)LENGTHS[m_lengthIndex]).c_str());
}

void AIPopup::setStatus(std::string const& text) {
    m_status->setString(text.c_str());
}

void AIPopup::tick(float dt) {
    m_elapsed += dt;
    int secs = (int)m_elapsed;
    if (secs < 2) {
        m_timer->setString("Sending your request...");
    } else {
        m_timer->setString(fmt::format(
            "The AI is designing your level... {}s\n(big levels take 30 to 120 seconds)", secs
        ).c_str());
    }
}

void AIPopup::setBusy(bool busy) {
    if (busy) {
        m_elapsed = 0;
        this->tick(0);
        this->schedule(schedule_selector(AIPopup::tick), 0.5f);
    } else {
        this->unschedule(schedule_selector(AIPopup::tick));
    }
    m_timer->setVisible(busy);
    m_spinner->setVisible(busy);
    m_status->setVisible(!busy);
    m_generateBtn->setEnabled(!busy);
    m_askBtn->setEnabled(!busy);
}

void AIPopup::onStyle(CCObject*) {
    m_settings.style = (lb::Style)(((int)m_settings.style + 1) % lb::STYLE_COUNT);
    this->refreshLabels();
}

void AIPopup::onDifficulty(CCObject*) {
    m_settings.difficulty = m_settings.difficulty % 10 + 1;
    this->refreshLabels();
}

void AIPopup::onLength(CCObject*) {
    m_lengthIndex = (m_lengthIndex + 1) % 5;
    this->refreshLabels();
}

void AIPopup::onSettings(CCObject*) {
    geode::openSettingsPopup(Mod::get());
}

void AIPopup::confirmClear(bool willClear, geode::Function<void()> action) {
    int count = bridge::objectCount(m_ui);
    if (!willClear || count == 0) {
        action();
        return;
    }
    geode::createQuickPopup(
        "Replace level",
        fmt::format("This deletes all <cr>{}</c> objects in the level and <cr>cannot be undone</c>.", count),
        "Cancel", "Replace",
        [action = std::move(action)](FLAlertLayer*, bool replace) mutable {
            if (replace) action();
        }
    );
}

void AIPopup::onGenerate(CCObject*) {
    this->confirmClear(m_replaceToggle->isToggled(), [this] { this->generateOffline(); });
}

void AIPopup::onReroll(CCObject*) {
    if (!m_canReroll) {
        this->setStatus("Nothing to re-roll yet. Press **Generate** first; Re-roll then undoes it and builds a new one with the same settings.");
        return;
    }
    // The last Generate was one undoable paste, so undoing removes exactly it.
    m_ui->undoLastAction(nullptr);
    m_canReroll = false;
    this->generateOffline(false);
}

void AIPopup::rememberPrompt(std::string const& prompt) {
    std::string trimmed = string::trim(prompt);
    if (trimmed.empty()) return;
    auto history = Mod::get()->getSavedValue<std::vector<std::string>>("prompt-history");
    std::erase(history, trimmed);
    history.insert(history.begin(), trimmed);
    if (history.size() > MAX_HISTORY) history.resize(MAX_HISTORY);
    Mod::get()->setSavedValue("prompt-history", history);
    m_historyIndex = -1;
}

void AIPopup::onHistory(CCObject*) {
    auto history = Mod::get()->getSavedValue<std::vector<std::string>>("prompt-history");
    if (history.empty()) {
        this->setStatus("No earlier prompts yet. Prompts you use with Generate or Ask AI are remembered here.");
        return;
    }
    m_historyIndex = (m_historyIndex + 1) % (int)history.size();
    m_prompt->setString(history[m_historyIndex]);
}

void AIPopup::onQuickAsk(CCObject* sender) {
    int tag = static_cast<CCNode*>(sender)->getTag();
    if (tag < 0 || tag > 2) return;
    m_prompt->setString(QUICK_PROMPTS[tag]);
    this->onAskAI(nullptr);
}

void AIPopup::generateOffline(bool allowClear) {
    lb::Settings base = m_settings;
    base.seconds = LENGTHS[m_lengthIndex];
    base.seed = randomSeed();
    auto plan = lb::planFromPrompt(m_prompt->getString(), base);
    lb::Settings s = plan.settings;
    std::string understood = plan.summary;
    this->rememberPrompt(m_prompt->getString());

    if (allowClear && m_replaceToggle->isToggled()) bridge::clearLevel(m_ui);

    lb::Request req;
    req.sections = plan.sections;
    req.theme = plan.theme;
    req.seed = s.seed;
    req.startBlock = bridge::levelEndBlock(m_ui);
    auto result = lb::generate(req);
    int added = bridge::addObjects(m_ui, result.objs);
    m_canReroll = added > 0;

    std::string parts;
    for (auto const& sec : req.sections) {
        if (!parts.empty()) parts += ", ";
        parts += lb::modeName(sec.mode);
    }
    this->setStatus(fmt::format(
        "I read your prompt as: **{}**\n\nAdded {} objects from x={:.0f} to x={:.0f} blocks ({}).\n\n"
        "Playtest it and fix anything that feels unfair. One undo removes it, or press "
        "**Re-roll** for a new one. Type `seed {}` to get this exact layout again.",
        understood, added, req.startBlock, result.endBlock, parts, s.seed
    ));
}

void AIPopup::onAskAI(CCObject*) {
    std::string prompt = m_prompt->getString();
    if (string::trim(prompt).empty()) {
        this->setStatus("Type what you want first, for example: `make a 40 second hell themed wave level` or `delete everything after x=200`.");
        return;
    }
    if (Mod::get()->getSettingValue<std::string>("api-key").empty()) {
        this->setStatus(
            "**Ask AI needs a Claude API key.**\n\nCreate one at console.anthropic.com, then tap "
            "the gear in the corner and paste it into *Claude API key*. Requests are billed to "
            "your Anthropic account.\n\nThe **Generate** button works without a key."
        );
        return;
    }

    int listed = 0, total = 0;
    int maxObjects = (int)Mod::get()->getSettingValue<int64_t>("context-objects");
    std::string context = bridge::describeLevel(m_ui, maxObjects, listed, total);

    m_pendingPrompt = prompt;
    this->rememberPrompt(prompt);
    m_canReroll = false;
    this->setBusy(true);
    auto request = ai::buildRequest(prompt, context, g_history);
    m_request.spawn(request.post(ai::API_URL), [this, listed, total](web::WebResponse res) {
        this->setBusy(false);
        std::string raw;
        auto plan = ai::readResponse(res, raw);
        if (!plan) {
            this->setStatus("**Error:** " + plan.unwrapErr());
            return;
        }
        g_history.push_back({m_pendingPrompt, raw});
        if (g_history.size() > MAX_TURNS) g_history.erase(g_history.begin());

        ai::Plan p = std::move(plan).unwrap();
        if (listed < total) {
            p.reply += fmt::format(
                "\n\n*The AI only saw the first {} of {} objects. Raise \"Objects shown to the AI\" in the settings to show it more.*",
                listed, total
            );
        }
        if (m_replaceToggle->isToggled() && !p.sections.empty()) p.clearLevel = true;
        this->confirmClear(p.clearLevel, [this, p = std::move(p)] { this->applyPlan(p); });
    });
}

void AIPopup::applyPlan(ai::Plan const& plan) {
    auto stats = bridge::applyPlan(m_ui, plan, randomSeed());
    std::string summary = plan.reply.empty() ? "Done." : plan.reply;
    if (stats.added || stats.removed || stats.changed) {
        summary += fmt::format(
            "\n\nAdded {}, changed {}, removed {} objects.", stats.added, stats.changed, stats.removed
        );
    }
    this->setStatus(summary);
}

#pragma once

#include <Geode/Geode.hpp>
#include <Geode/ui/MDTextArea.hpp>
#include <Geode/ui/TextInput.hpp>
#include <Geode/utils/async.hpp>
#include <Geode/utils/web.hpp>

#include "AIClient.hpp"
#include "LevelBuilder.hpp"

class AIPopup : public geode::Popup {
public:
    static AIPopup* create(EditorUI* ui);

    // Forget the AI conversation (called when an editor session starts).
    static void resetConversation();

protected:
    bool init(EditorUI* ui);

    void onStyle(cocos2d::CCObject*);
    void onDifficulty(cocos2d::CCObject*);
    void onLength(cocos2d::CCObject*);
    void onGenerate(cocos2d::CCObject*);
    void onAskAI(cocos2d::CCObject*);
    void onSettings(cocos2d::CCObject*);
    void onReroll(cocos2d::CCObject*);
    void onQuickAsk(cocos2d::CCObject*);
    void onHistory(cocos2d::CCObject*);
    void tick(float dt);

    void refreshLabels();
    void setStatus(std::string const& text);
    void setBusy(bool busy);
    void generateOffline(bool allowClear = true);
    void rememberPrompt(std::string const& prompt);
    void applyPlan(ai::Plan const& plan);
    // Runs `action` right away, or after a confirmation when it would wipe a level.
    void confirmClear(bool willClear, geode::Function<void()> action);

    EditorUI* m_ui = nullptr;
    geode::TextInput* m_prompt = nullptr;
    geode::MDTextArea* m_status = nullptr;
    ButtonSprite* m_styleSpr = nullptr;
    ButtonSprite* m_difficultySpr = nullptr;
    ButtonSprite* m_lengthSpr = nullptr;
    CCMenuItemToggler* m_replaceToggle = nullptr;
    CCMenuItemSpriteExtra* m_generateBtn = nullptr;
    CCMenuItemSpriteExtra* m_askBtn = nullptr;
    cocos2d::CCNode* m_spinner = nullptr;
    cocos2d::CCLabelBMFont* m_timer = nullptr;
    float m_elapsed = 0;

    lb::Settings m_settings;
    int m_lengthIndex = 2;
    int m_historyIndex = -1;
    bool m_canReroll = false; // the last thing done was an offline Generate that can be undone
    std::string m_pendingPrompt;
    geode::async::TaskHolder<geode::utils::web::WebResponse> m_request;
};

#include "EditorBridge.hpp"

#include <algorithm>
#include <map>

using namespace geode::prelude;

namespace bridge {

namespace {

using Props = std::vector<std::pair<int, std::string>>;

std::vector<Ref<GameObject>> allObjects(EditorUI* ui) {
    std::vector<Ref<GameObject>> out;
    auto arr = ui->m_editorLayer->m_objects;
    if (!arr) return out;
    out.reserve(arr->count());
    for (auto obj : CCArrayExt<GameObject*>(arr)) {
        if (obj) out.emplace_back(obj);
    }
    return out;
}

Props saveProps(EditorUI* ui, GameObject* obj) {
    Props out;
    std::string save = obj->getSaveString(ui->m_editorLayer);
    auto parts = string::split(save, ",");
    for (size_t i = 0; i + 1 < parts.size(); i += 2) {
        auto key = numFromString<int>(parts[i]);
        if (key) out.emplace_back(key.unwrap(), parts[i + 1]);
    }
    return out;
}

std::string joinProps(Props const& props) {
    std::string s;
    for (auto const& [k, v] : props) {
        if (!s.empty()) s += ",";
        s += fmt::format("{},{}", k, v);
    }
    return s + ";";
}

void setProp(Props& props, int key, std::string value) {
    for (auto& [k, v] : props) {
        if (k == key) { v = std::move(value); return; }
    }
    props.emplace_back(key, std::move(value));
}

float propFloat(Props const& props, int key, float fallback) {
    for (auto const& [k, v] : props) {
        if (k == key) return numFromString<float>(v).unwrapOr(fallback);
    }
    return fallback;
}

// The editor draws objects shifted from their saved position. Measure the
// shift on a real object instead of assuming a constant.
CCPoint saveOffset(EditorUI* ui, std::vector<Ref<GameObject>> const& objs) {
    if (objs.empty()) return {0, 0};
    GameObject* obj = objs.front();
    auto props = saveProps(ui, obj);
    return {
        obj->getPositionX() - propFloat(props, 2, obj->getPositionX()),
        obj->getPositionY() - propFloat(props, 3, obj->getPositionY()),
    };
}

int pasteString(EditorUI* ui, std::string const& str) {
    if (str.empty()) return 0;
    auto created = ui->pasteObjects(str, false, false);
    int count = created ? created->count() : 0;
    ui->deselectAll();
    return count;
}

} // namespace

int objectCount(EditorUI* ui) {
    auto arr = ui->m_editorLayer->m_objects;
    return arr ? arr->count() : 0;
}

float levelEndBlock(EditorUI* ui) {
    auto objs = allObjects(ui);
    if (objs.empty()) return 0;
    auto offset = saveOffset(ui, objs);
    float maxX = 0;
    for (auto const& obj : objs) maxX = std::max(maxX, obj->getPositionX() - offset.x);
    return std::ceil(maxX / lb::BLOCK) + 1;
}

std::string describeLevel(EditorUI* ui, int maxObjects, int& listed, int& total) {
    auto objs = allObjects(ui);
    total = (int)objs.size();
    listed = 0;
    if (objs.empty()) return "The level is empty.";

    auto offset = saveOffset(ui, objs);
    std::sort(objs.begin(), objs.end(), [](auto const& a, auto const& b) {
        return a->getPositionX() < b->getPositionX();
    });
    float endBlock = (objs.back()->getPositionX() - offset.x) / lb::BLOCK;

    std::string text = fmt::format(
        "{} objects, from x=0 to x={:.0f} blocks.\n", total, endBlock
    );

    std::map<int, int> perId;
    for (auto const& obj : objs) perId[obj->m_objectID]++;
    text += "Object ids and how many of each: ";
    for (auto const& [id, n] : perId) text += fmt::format("{}x{} ", id, n);
    text += "\n";

    listed = std::min(total, std::max(0, maxObjects));
    if (listed > 0) {
        text += "Objects as id,x,y in blocks, sorted by x:\n";
        for (int i = 0; i < listed; i++) {
            GameObject* obj = objs[i];
            text += fmt::format("{},{:.1f},{:.1f};", obj->m_objectID,
                (obj->getPositionX() - offset.x) / lb::BLOCK,
                (obj->getPositionY() - offset.y) / lb::BLOCK);
        }
        text += "\n";
    }
    if (listed < total) {
        text += fmt::format(
            "Only the first {} of {} objects are listed above; the rest of the level is "
            "not shown to you. Say so if the request depends on objects you cannot see.\n",
            listed, total
        );
    }
    return text;
}

void clearLevel(EditorUI* ui) {
    ui->deselectAll();
    for (auto const& obj : allObjects(ui)) ui->m_editorLayer->removeObject(obj, true);
    ui->updateButtons();
}

int addObjects(EditorUI* ui, std::vector<lb::Obj> const& objs) {
    return pasteString(ui, lb::serialize(objs));
}

Stats applyPlan(EditorUI* ui, ai::Plan const& plan, uint32_t seed) {
    Stats stats;
    auto layer = ui->m_editorLayer;

    if (plan.clearLevel) {
        stats.removed += objectCount(ui);
        clearLevel(ui);
    }

    if (!plan.edits.empty()) {
        ui->deselectAll();
        auto objs = allObjects(ui);
        auto offset = saveOffset(ui, objs);
        std::string rebuilt;
        for (auto const& edit : plan.edits) {
            for (auto& obj : objs) {
                if (!obj) continue; // already handled by an earlier edit
                float bx = (obj->getPositionX() - offset.x) / lb::BLOCK;
                float by = (obj->getPositionY() - offset.y) / lb::BLOCK;
                if (bx < edit.xMin || bx > edit.xMax || by < edit.yMin || by > edit.yMax) continue;
                if (edit.objectId != 0 && obj->m_objectID != edit.objectId) continue;

                if (edit.op == ai::Edit::Op::Delete) {
                    stats.removed++;
                } else {
                    // Rewrite the object: change its saved properties and paste it back.
                    auto props = saveProps(ui, obj);
                    if (edit.op == ai::Edit::Op::Move) {
                        setProp(props, 2, fmt::format("{:.2f}", propFloat(props, 2, 0) + edit.dx * lb::BLOCK));
                        setProp(props, 3, fmt::format("{:.2f}", propFloat(props, 3, 0) + edit.dy * lb::BLOCK));
                    } else {
                        for (auto const& [k, v] : edit.props) setProp(props, k, v);
                    }
                    rebuilt += joinProps(props);
                    stats.changed++;
                }
                layer->removeObject(obj, false);
                obj = nullptr;
            }
        }
        pasteString(ui, rebuilt);
    }

    if (!plan.sections.empty()) {
        lb::Request req;
        req.sections = plan.sections;
        req.seed = seed;
        req.applyTheme = plan.hasTheme;
        if (plan.hasTheme) req.theme = plan.theme;
        req.startBlock = plan.sectionsStart >= 0 ? plan.sectionsStart : levelEndBlock(ui);
        stats.added += addObjects(ui, lb::generate(req).objs);
    } else if (plan.hasTheme) {
        // colours only: an empty generation still emits the colour triggers
        lb::Request req;
        req.theme = plan.theme;
        req.startBlock = 1.5f;
        stats.added += addObjects(ui, lb::generate(req).objs);
    }

    if (!plan.objects.empty()) stats.added += addObjects(ui, plan.objects);

    ui->updateButtons();
    return stats;
}

} // namespace bridge

#pragma once

#include <Geode/Geode.hpp>

#include "AIClient.hpp"
#include "LevelBuilder.hpp"

// Everything that touches the open editor.
namespace bridge {

struct Stats {
    int added = 0;
    int removed = 0;
    int changed = 0;
};

int objectCount(EditorUI* ui);

// x (in blocks) just past the right-most object, 0 for an empty level.
float levelEndBlock(EditorUI* ui);

// Text description of the level for the AI. Lists at most `maxObjects`
// objects; `listed` and `total` report how many made it in.
std::string describeLevel(EditorUI* ui, int maxObjects, int& listed, int& total);

void clearLevel(EditorUI* ui);

// Adds objects as one undoable step. Returns how many were created.
int addObjects(EditorUI* ui, std::vector<lb::Obj> const& objs);

// Runs a full AI plan: clear, edits, generated sections, hand-placed objects.
Stats applyPlan(EditorUI* ui, ai::Plan const& plan, uint32_t seed);

} // namespace bridge

#include "LevelBuilder.hpp"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <set>

namespace lb {

namespace {

// ---- object ids -----------------------------------------------------------
constexpr int ID_BLOCK = 1;
constexpr int ID_SPIKE = 8;
constexpr int ID_GRAVITY_NORMAL = 10;
constexpr int ID_YELLOW_ORB = 36;
constexpr int ID_SAW_SMALL = 98;
constexpr int ID_COLOR_TRIGGER = 899;
constexpr int ID_PULSE_TRIGGER = 1006;

constexpr int MODE_PORTAL[] = {12, 13, 47, 111, 660, 745, 1331, 1933};
constexpr int SPEED_PORTAL[] = {200, 201, 202, 203, 1334};
constexpr float SPEED_BPS[] = {8.37f, 10.39f, 12.91f, 15.6f, 19.2f};

// colour channels
constexpr int CH_BLOCK = 1;
constexpr int CH_HAZARD = 2;
constexpr int CH_BG = 1000;
constexpr int CH_GROUND = 1001;
constexpr int CH_GROUND2 = 1009;

constexpr int CORRIDOR_TOP = 10;  // flying modes are 10 blocks tall
constexpr int TRANSITION_CEIL = 4; // every section starts and ends inside y 0..4

bool isCorridor(Mode m) {
    return m != Mode::Cube && m != Mode::Robot;
}

std::string num(float v) {
    char buf[32];
    std::snprintf(buf, sizeof buf, "%.2f", v);
    std::string s = buf;
    while (!s.empty() && s.back() == '0') s.pop_back();
    if (!s.empty() && s.back() == '.') s.pop_back();
    if (s == "-0") s = "0";
    return s;
}

struct Gen {
    std::mt19937 rng;
    Theme theme;
    std::vector<Obj> out;

    int ri(int a, int b) {
        if (b < a) b = a;
        return std::uniform_int_distribution<int>(a, b)(rng);
    }
    float rf() { return std::uniform_real_distribution<float>(0.f, 1.f)(rng); }
    bool chance(float p) { return rf() < p; }

    Obj& add(int id, float bx, float by) {
        Obj o;
        o.id = id;
        o.x = bx * BLOCK;
        o.y = by * BLOCK;
        out.push_back(std::move(o));
        return out.back();
    }
    void block(int gx, int gy) {
        add(ID_BLOCK, gx + 0.5f, gy + 0.5f).color = CH_BLOCK;
    }
    void spike(int gx, int gy, bool ceiling = false) {
        Obj& o = add(ID_SPIKE, gx + 0.5f, gy + 0.5f);
        o.color = CH_HAZARD;
        o.flipY = ceiling;
    }
    void colorTrigger(float bx, float by, int channel, Color c, float duration) {
        Obj& o = add(ID_COLOR_TRIGGER, bx, by);
        o.extra = {
            {7, std::to_string(c.r)}, {8, std::to_string(c.g)}, {9, std::to_string(c.b)},
            {10, num(duration)}, {35, "1"}, {23, std::to_string(channel)},
        };
    }
    void pulseTrigger(float bx, float by, int channel, Color c) {
        Obj& o = add(ID_PULSE_TRIGGER, bx, by);
        o.extra = {
            {7, std::to_string(c.r)}, {8, std::to_string(c.g)}, {9, std::to_string(c.b)},
            {45, "0.05"}, {46, "0.05"}, {47, "0.4"}, {48, "0"},
            {51, std::to_string(channel)}, {52, "0"},
        };
    }

    // Fills the floor (0..top-1) and ceiling (bot..9) of a corridor as a thin
    // skin that is thick enough to close every step between columns.
    void corridorSkin(int x0, std::vector<int> const& top, std::vector<int> const& bot) {
        int n = (int)top.size();
        for (int i = 0; i < n; i++) {
            bool cap = i == 0 || i == n - 1;
            int lowT = top[i], highB = bot[i];
            if (i > 0) { lowT = std::min(lowT, top[i - 1]); highB = std::max(highB, bot[i - 1]); }
            if (i + 1 < n) { lowT = std::min(lowT, top[i + 1]); highB = std::max(highB, bot[i + 1]); }
            int from = cap ? 0 : std::max(0, lowT - 1);
            for (int gy = from; gy < top[i]; gy++) block(x0 + i, gy);
            int to = cap ? CORRIDOR_TOP - 1 : std::min(CORRIDOR_TOP - 1, highB);
            for (int gy = bot[i]; gy <= to; gy++) block(x0 + i, gy);
        }
    }

    // ---- sections ---------------------------------------------------------

    void cubeSection(int x0, int n, Section const& s) {
        int d = s.difficulty;
        float jump = SPEED_BPS[s.speed] * 0.42f; // blocks covered by one jump
        int maxSpikes = std::clamp((int)(jump - 1.3f), 1, 6);
        int cap = d >= 8 ? maxSpikes : d >= 5 ? std::max(1, maxSpikes - 1) : d >= 3 ? std::min(2, maxSpikes) : 1;
        int gap = std::max(2, (int)std::lround(jump * (0.6f + (10 - d) * 0.22f)) + 1);
        int stepW = std::max(2, (int)std::ceil(jump * 0.5f));
        int orbLen = std::clamp((int)(1.5f * jump - 2.f), maxSpikes + 1, 9);

        int pos = 3;
        while (true) {
            int roll = ri(0, 99);
            int kind = 0; // spikes
            if (d >= 6 && roll < 15) kind = 3;      // orb gap
            else if (d >= 4 && roll < 35) kind = 2; // stairs
            else if (d >= 3 && roll < 60) kind = 1; // block + spikes

            int steps = ri(2, 3);
            int need = kind == 3 ? orbLen : kind == 2 ? steps * stepW + stepW : 8;
            if (pos + need + 3 > n) break;

            int gx = x0 + pos;
            if (kind == 0) {
                int k = ri(1, cap);
                for (int i = 0; i < k; i++) spike(gx + i, 0);
                pos += k;
            } else if (kind == 1) {
                int w = ri(1, 3);
                int k = std::max(1, ri(1, cap) - 1);
                for (int i = 0; i < w; i++) block(gx + i, 0);
                for (int i = 0; i < k; i++) spike(gx + w + i, 0);
                pos += w + k;
            } else if (kind == 2) {
                for (int st = 0; st < steps; st++)
                    for (int i = 0; i < stepW; i++)
                        for (int gy = 0; gy <= st; gy++) block(gx + st * stepW + i, gy);
                pos += steps * stepW + stepW;
            } else {
                for (int i = 0; i < orbLen; i++) spike(gx + i, 0);
                add(ID_YELLOW_ORB, gx + 0.5f * jump - 0.2f, 2.3f);
                pos += orbLen;
            }
            pos += gap + ri(0, (10 - d) / 2);
        }
    }

    void shipSection(int x0, int n, Section const& s, bool swing) {
        int d = s.difficulty;
        float maxSlope = 0.35f + 0.04f * d;
        int tail = (int)std::ceil(8.f / maxSlope) + 4;
        float gapTarget = std::clamp(std::round(7.2f - 0.42f * d), 3.f, 7.f) + (swing ? 1.f : 0.f);

        std::vector<int> top(n), bot(n);
        float c = 2, h = 4, target = 2;
        int hold = 0;
        for (int i = 0; i < n; i++) {
            bool entry = i < 3, leaving = i >= n - tail;
            float wantC = target, wantH = gapTarget;
            if (entry || leaving) { wantC = 2; wantH = 4; }
            else if (hold-- <= 0) {
                float lo = gapTarget / 2 + 0.5f, hi = CORRIDOR_TOP - gapTarget / 2 - 0.5f;
                target = lo + rf() * std::max(0.f, hi - lo);
                hold = ri(4, 10);
                wantC = target;
            }
            c += std::clamp(wantC - c, -maxSlope, maxSlope);
            h += std::clamp(wantH - h, -0.5f, 0.5f);
            int t = std::max(0, (int)std::lround(c - h / 2));
            int b = std::min(CORRIDOR_TOP, t + (int)std::lround(h));
            top[i] = t;
            bot[i] = b;
        }
        // the last columns are exactly the 0..4 exit window
        for (int i = std::max(0, n - 3); i < n; i++) { top[i] = 0; bot[i] = TRANSITION_CEIL; }
        corridorSkin(x0, top, bot);

        int sinceFloat = 0;
        for (int i = 5; i < n - 5; i++) {
            int gapH = bot[i] - top[i];
            bool flat = top[i - 1] == top[i] && top[i + 1] == top[i] && bot[i - 1] == bot[i] && bot[i + 1] == bot[i];
            sinceFloat++;
            if (!flat) continue;
            if (gapH >= 6 && sinceFloat > 7 && chance(0.04f + 0.012f * d)) {
                int mid = (top[i] + bot[i]) / 2;
                if (theme.saws) add(ID_SAW_SMALL, x0 + i + 0.5f, (float)mid).color = CH_HAZARD;
                else block(x0 + i, mid);
                sinceFloat = 0;
            } else if (gapH >= 4 && chance(0.025f * d)) {
                if (chance(0.5f)) spike(x0 + i, top[i]);
                else spike(x0 + i, bot[i] - 1, true);
            }
        }
    }

    void ufoSection(int x0, int n, Section const& s) {
        int d = s.difficulty;
        float jump = SPEED_BPS[s.speed] * 0.42f;
        int spacing = std::max(5, (int)std::lround(jump * 1.5f + (10 - d) * 0.4f));
        int gate = std::clamp((int)std::lround(6.f - 0.3f * d), 3, 6);

        auto pillar = [&](int gx, int from, int to) {
            for (int gy = 0; gy < from; gy++) block(gx, gy);
            for (int gy = to; gy < CORRIDOR_TOP; gy++) block(gx, gy);
        };
        pillar(x0, 0, TRANSITION_CEIL);
        pillar(x0 + n - 1, 0, TRANSITION_CEIL);

        int count = (n - 2 * spacing) / spacing;
        int bottom = 0;
        for (int k = 0; k < count; k++) {
            int left = count - 1 - k; // gates still to come after this one
            int hi = std::min(CORRIDOR_TOP - gate, 1 + left * 3);
            bottom = std::clamp(bottom + ri(-3, 3), 0, std::max(0, hi));
            int gx = x0 + spacing * (k + 1);
            pillar(gx, bottom, bottom + gate);
            if (theme.saws && gate >= 5 && chance(0.3f))
                add(ID_SAW_SMALL, gx + 0.5f + spacing / 2, bottom + gate / 2.f).color = CH_HAZARD;
        }
    }

    void waveSection(int x0, int n, Section const& s) {
        int d = s.difficulty;
        float halfTarget = std::clamp(3.4f - 0.23f * d, 1.2f, 3.5f);
        int segLo = d >= 7 ? 2 : 4;
        int segHi = std::max(segLo + 1, 12 - d);

        std::vector<int> top(n), bot(n);
        float c = 2, w = 2;
        int dir = 1, seg = ri(segLo, segHi);
        bool returning = false;
        for (int i = 0; i < n; i++) {
            int remaining = n - 1 - i;
            if (i >= 3 && !returning && remaining <= (int)(c - 2) + 6) returning = true;
            if (i < 3 || remaining < 3) {
                c = 2; w = 2;
            } else if (returning) {
                w += std::clamp(2.f - w, -0.25f, 0.25f);
                if (c > 2) c -= 1;
            } else {
                w += std::clamp(halfTarget - w, -0.25f, 0.25f);
                if (--seg <= 0) { dir = -dir; seg = ri(segLo, segHi); }
                if (c + dir + w + 1 > CORRIDOR_TOP) dir = -1;
                if (c + dir - w - 1 < 0) dir = 1;
                c += dir;
            }
            top[i] = std::max(0, (int)std::floor(c - w));
            bot[i] = std::min(CORRIDOR_TOP, (int)std::ceil(c + w));
        }
        corridorSkin(x0, top, bot);
    }

    void ballSection(int x0, int n, Section const& s) {
        int d = s.difficulty;
        for (int i = 0; i < n; i++) block(x0 + i, TRANSITION_CEIL);
        int safe = (int)std::ceil(SPEED_BPS[s.speed] * 0.32f) + std::max(1, (10 - d) / 2);
        int pos = 3;
        bool onFloor = true;
        while (true) {
            int z = ri(2, 2 + d / 2);
            if (pos + safe + z + safe > n) break;
            pos += safe;
            for (int i = 0; i < z; i++) {
                if (onFloor) spike(x0 + pos + i, 0);
                else spike(x0 + pos + i, TRANSITION_CEIL - 1, true);
            }
            pos += z;
            onFloor = !onFloor;
        }
    }

    void section(int x0, int n, Section const& s) {
        switch (s.mode) {
            case Mode::Cube:
            case Mode::Robot: cubeSection(x0, n, s); break;
            case Mode::Ship: shipSection(x0, n, s, false); break;
            case Mode::Swing: shipSection(x0, n, s, true); break;
            case Mode::Ufo: ufoSection(x0, n, s); break;
            case Mode::Wave: waveSection(x0, n, s); break;
            case Mode::Ball:
            case Mode::Spider: ballSection(x0, n, s); break;
        }
    }

    // Portals between two sections. Returns how many blocks it used.
    int transition(int x, bool first, Mode prev, int prevSpeed, Section const& next) {
        bool prevFly = !first && isCorridor(prev);
        bool nextFly = isCorridor(next.mode);
        bool changed = first || prev != next.mode || prevSpeed != next.speed;
        if (!changed && !prevFly) return 2;

        const int len = 6;
        if (prevFly || nextFly) {
            // keep the player inside y 0..4 so the portals cannot be skipped
            for (int i = prevFly ? 0 : 3; i < len; i++) block(x + i, TRANSITION_CEIL);
        }
        const float portalY = 2.f;
        if (first || prevFly) add(ID_GRAVITY_NORMAL, x + 1.f, portalY);
        if (first || prev != next.mode) add(MODE_PORTAL[(int)next.mode], x + 2.5f, portalY);
        if (first || prevSpeed != next.speed) add(SPEED_PORTAL[next.speed], x + 4.f, portalY);
        return len;
    }
};

Color scaled(Color c, float f) {
    return Color{(int)(c.r * f), (int)(c.g * f), (int)(c.b * f)};
}

// Rotates the colour channels, used to change the hue between sections.
Color rotated(Color c, int k) {
    switch (((k % 3) + 3) % 3) {
        case 1: return Color{c.b, c.r, c.g};
        case 2: return Color{c.g, c.b, c.r};
        default: return c;
    }
}

// Safety pass: one block per cell, and no spike buried inside a block.
void sanitize(std::vector<Obj>& objs) {
    auto key = [](Obj const& o) {
        long long cx = (long long)std::floor(o.x / BLOCK), cy = (long long)std::floor(o.y / BLOCK);
        return cx * 100000 + cy;
    };
    std::set<long long> blocks;
    std::vector<Obj> kept;
    kept.reserve(objs.size());
    for (auto& o : objs) {
        if (o.id == ID_BLOCK && !blocks.insert(key(o)).second) continue;
        kept.push_back(std::move(o));
    }
    objs.clear();
    for (auto& o : kept) {
        if (o.id == ID_SPIKE && blocks.count(key(o))) continue;
        objs.push_back(std::move(o));
    }
}

std::string lower(std::string s) {
    for (auto& ch : s) ch = (char)std::tolower((unsigned char)ch);
    return s;
}

} // namespace

float blocksPerSecond(int speed) {
    return SPEED_BPS[std::clamp(speed, 0, 4)];
}

char const* styleName(Style s) {
    switch (s) {
        case Style::Classic: return "Classic";
        case Style::HellDemon: return "Hell Demon";
        case Style::NeonMix: return "Neon Mix";
        case Style::WaveRush: return "Wave Rush";
        case Style::SkyFlight: return "Sky Flight";
        case Style::Toxic: return "Toxic";
        case Style::Space: return "Space";
        case Style::Sunset: return "Sunset";
        case Style::Ice: return "Ice";
        case Style::Candy: return "Candy";
    }
    return "Classic";
}

char const* modeName(Mode m) {
    constexpr char const* names[] = {"cube", "ship", "ball", "ufo", "wave", "robot", "spider", "swing"};
    return names[(int)m];
}

bool parseMode(std::string const& name, Mode& out) {
    std::string n = lower(name);
    for (int i = 0; i < 8; i++) {
        if (n == modeName((Mode)i)) { out = (Mode)i; return true; }
    }
    return false;
}

bool parseHexColor(std::string const& hex, Color& out) {
    std::string h = hex;
    if (!h.empty() && h[0] == '#') h.erase(0, 1);
    if (h.size() != 6) return false;
    for (char ch : h) if (!std::isxdigit((unsigned char)ch)) return false;
    long v = std::strtol(h.c_str(), nullptr, 16);
    out = Color{(int)((v >> 16) & 255), (int)((v >> 8) & 255), (int)(v & 255)};
    return true;
}

std::string serialize(std::vector<Obj> const& objs) {
    std::string s;
    s.reserve(objs.size() * 28);
    for (auto const& o : objs) {
        s += "1," + std::to_string(o.id) + ",2," + num(o.x) + ",3," + num(o.y);
        if (o.flipX) s += ",4,1";
        if (o.flipY) s += ",5,1";
        if (o.rot != 0) s += ",6," + num(o.rot);
        if (o.scale != 1 && o.scale > 0) s += ",32," + num(o.scale);
        if (o.color > 0) s += ",21," + std::to_string(o.color);
        for (auto const& [k, v] : o.extra) s += "," + std::to_string(k) + "," + v;
        s += ";";
    }
    return s;
}

Theme presetTheme(Style style) {
    Theme t;
    switch (style) {
        case Style::Classic:
            break;
        case Style::HellDemon:
            t.bg = {45, 0, 0}; t.ground = {25, 0, 0};
            t.block = {10, 10, 10}; t.hazard = {255, 40, 40};
            t.pulses = true; t.saws = true;
            break;
        case Style::NeonMix:
            t.bg = {20, 0, 60}; t.ground = {60, 0, 140};
            t.block = {0, 255, 220}; t.hazard = {255, 0, 200};
            t.pulses = true; t.cycles = true;
            break;
        case Style::WaveRush:
            t.bg = {0, 30, 60}; t.ground = {0, 60, 110};
            t.block = {120, 220, 255}; t.hazard = {255, 255, 255};
            break;
        case Style::SkyFlight:
            t.bg = {90, 170, 255}; t.ground = {40, 110, 210};
            t.block = {255, 255, 255}; t.hazard = {255, 220, 120};
            break;
        case Style::Toxic:
            t.bg = {10, 40, 5}; t.ground = {20, 70, 10};
            t.block = {120, 255, 40}; t.hazard = {230, 255, 0};
            t.pulses = true; t.saws = true;
            break;
        case Style::Space:
            t.bg = {8, 5, 30}; t.ground = {25, 15, 70};
            t.block = {170, 170, 255}; t.hazard = {255, 120, 255};
            t.pulses = true;
            break;
        case Style::Sunset:
            t.bg = {255, 110, 40}; t.ground = {120, 30, 60};
            t.block = {255, 235, 190}; t.hazard = {90, 10, 60};
            break;
        case Style::Ice:
            t.bg = {170, 225, 255}; t.ground = {80, 150, 215};
            t.block = {255, 255, 255}; t.hazard = {40, 90, 190};
            break;
        case Style::Candy:
            t.bg = {255, 140, 200}; t.ground = {200, 80, 160};
            t.block = {255, 255, 255}; t.hazard = {120, 60, 255};
            t.pulses = true; t.cycles = true;
            break;
    }
    return t;
}

std::vector<Section> presetSections(Settings const& s) {
    // weights: cube, ship, ball, ufo, wave, robot, spider, swing
    static const int weights[STYLE_COUNT][8] = {
        {5, 3, 2, 1, 1, 1, 0, 0},
        {2, 3, 1, 2, 5, 0, 1, 0},
        {2, 2, 2, 2, 2, 2, 2, 2},
        {1, 1, 0, 0, 8, 0, 0, 0},
        {1, 5, 0, 3, 1, 0, 0, 3},
        {3, 2, 2, 1, 3, 1, 1, 0},
        {1, 4, 0, 4, 2, 0, 0, 2},
        {4, 3, 1, 1, 1, 1, 0, 1},
        {3, 2, 1, 1, 2, 1, 1, 0},
        {3, 1, 3, 2, 1, 2, 1, 1},
    };
    std::mt19937 rng(s.seed * 2654435761u + 17);
    auto ri = [&](int a, int b) { return std::uniform_int_distribution<int>(a, b)(rng); };

    int d = std::clamp(s.difficulty, 1, 10);
    int speedLo = d <= 6 ? 1 : 2;
    int speedHi = d <= 2 ? 1 : d <= 4 ? 2 : d <= 8 ? 3 : 4;
    auto const& w = weights[(int)s.style];
    int total = 0;
    for (int v : w) total += v;

    std::vector<Section> out;
    float left = std::clamp(s.seconds, 5.f, 600.f);
    int prev = -1;
    while (left > 1.f) {
        int mode = 0;
        for (int attempt = 0; attempt < 4; attempt++) {
            int r = ri(0, total - 1);
            for (mode = 0; mode < 8; mode++) {
                if (r < w[mode]) break;
                r -= w[mode];
            }
            if (mode != prev) break;
        }
        Section sec;
        sec.mode = (Mode)mode;
        sec.speed = ri(speedLo, speedHi);
        sec.difficulty = std::clamp(d + ri(-1, 1), 1, 10);
        sec.seconds = std::min(left, (float)ri(5, 9));
        if (left - sec.seconds < 4.f) sec.seconds = left;
        left -= sec.seconds;
        prev = mode;
        out.push_back(sec);
    }
    return out;
}

namespace {

// Whole-word match (an optional plural "s" is allowed), so "ice" does not match "service".
bool hasWord(std::string const& text, std::string const& word) {
    size_t pos = 0;
    while ((pos = text.find(word, pos)) != std::string::npos) {
        size_t end = pos + word.size();
        bool startOk = pos == 0 || !std::isalnum((unsigned char)text[pos - 1]);
        bool endOk = end == text.size() || !std::isalnum((unsigned char)text[end]) ||
            (text[end] == 's' && (end + 1 == text.size() || !std::isalnum((unsigned char)text[end + 1])));
        if (startOk && endOk) return true;
        pos = end;
    }
    return false;
}

struct Tok {
    std::string w;
    bool num = false;
    double v = 0;
};

std::vector<Tok> tokenize(std::string const& p) {
    std::vector<Tok> out;
    size_t i = 0;
    while (i < p.size()) {
        unsigned char c = p[i];
        if (std::isdigit(c)) {
            size_t j = i;
            while (j < p.size() && (std::isdigit((unsigned char)p[j]) ||
                   (p[j] == '.' && j + 1 < p.size() && std::isdigit((unsigned char)p[j + 1])))) j++;
            Tok t;
            t.num = true;
            t.w = p.substr(i, j - i);
            t.v = std::atof(t.w.c_str());
            out.push_back(std::move(t));
            i = j;
        } else if (std::isalpha(c)) {
            size_t j = i;
            while (j < p.size() && std::isalpha((unsigned char)p[j])) j++;
            Tok t;
            t.w = p.substr(i, j - i);
            out.push_back(std::move(t));
            i = j;
        } else {
            i++;
        }
    }
    return out;
}

bool modeFromWord(std::string w, Mode& out) {
    if (w.size() > 3 && w.back() == 's') w.pop_back();
    if (w == "cube" || w == "cubes") { out = Mode::Cube; return true; }
    if (w == "ship" || w == "rocket") { out = Mode::Ship; return true; }
    if (w == "ball" || w == "roll") { out = Mode::Ball; return true; }
    if (w == "ufo") { out = Mode::Ufo; return true; }
    if (w == "wave" || w == "dart") { out = Mode::Wave; return true; }
    if (w == "robot") { out = Mode::Robot; return true; }
    if (w == "spider") { out = Mode::Spider; return true; }
    if (w == "swing" || w == "copter") { out = Mode::Swing; return true; }
    return false;
}

int speedFromWord(std::string const& w) {
    if (w == "slow" || w == "slower" || w == "half") return 0;
    if (w == "normal") return 1;
    if (w == "fast" || w == "faster" || w == "double") return 2;
    if (w == "triple") return 3;
    if (w == "quad" || w == "quadruple" || w == "fastest") return 4;
    return -1;
}

int speedFromMultiplier(double v) {
    if (v < 0.75) return 0;
    if (v < 1.5) return 1;
    if (v < 2.5) return 2;
    if (v < 3.5) return 3;
    return 4;
}

// "s", "sec", "seconds" -> 1, "min", "minutes" -> 60, anything else -> 0
int unitSeconds(std::string const& w) {
    if (w == "s" || w == "sec" || w == "secs" || w == "second" || w == "seconds") return 1;
    if (w == "m" || w == "min" || w == "mins" || w == "minute" || w == "minutes") return 60;
    return 0;
}

struct NamedColor { char const* name; Color c; };
const NamedColor COLORS[] = {
    {"red", {200, 20, 20}}, {"blue", {30, 90, 255}}, {"green", {30, 200, 60}},
    {"purple", {140, 50, 220}}, {"pink", {255, 110, 190}}, {"orange", {255, 140, 30}},
    {"yellow", {255, 220, 40}}, {"black", {10, 10, 10}}, {"white", {240, 240, 240}},
    {"cyan", {0, 220, 230}},
};

int luminance(Color c) { return (c.r * 3 + c.g * 6 + c.b) / 10; }

std::string fmt_plan_header(Settings const& s) {
    char buf[160];
    std::snprintf(buf, sizeof buf, "%s style, difficulty %d/10, seed %u. Plan: ",
        styleName(s.style), s.difficulty, s.seed);
    return buf;
}

} // namespace

std::string applyPromptKeywords(std::string const& prompt, Settings& s) {
    std::string p = lower(prompt);
    bool gotDifficulty = true;

    if (hasWord(p, "extreme")) s.difficulty = 10;
    else if (hasWord(p, "insane demon")) s.difficulty = 9;
    else if (hasWord(p, "easy demon")) s.difficulty = 7;
    else if (hasWord(p, "demon")) s.difficulty = 8;
    else if (hasWord(p, "insane")) s.difficulty = 6;
    else if (hasWord(p, "harder")) s.difficulty = 5;
    else if (hasWord(p, "hard")) s.difficulty = 4;
    else if (hasWord(p, "normal")) s.difficulty = 3;
    else if (hasWord(p, "easy")) s.difficulty = 2;
    else if (hasWord(p, "auto")) s.difficulty = 1;
    else gotDifficulty = false;

    if (hasWord(p, "hell") || hasWord(p, "blood") || hasWord(p, "bloodbath") || hasWord(p, "dark") || hasWord(p, "lava")) {
        s.style = Style::HellDemon;
        if (hasWord(p, "bloodbath")) s.difficulty = gotDifficulty ? std::max(s.difficulty, 9) : 10;
    }
    else if (hasWord(p, "toxic") || hasWord(p, "acid") || hasWord(p, "poison") || hasWord(p, "slime")) s.style = Style::Toxic;
    else if (hasWord(p, "space") || hasWord(p, "galaxy") || hasWord(p, "star") || hasWord(p, "cosmic")) s.style = Style::Space;
    else if (hasWord(p, "sunset") || hasWord(p, "sunrise") || hasWord(p, "desert")) s.style = Style::Sunset;
    else if (hasWord(p, "ice") || hasWord(p, "snow") || hasWord(p, "frozen") || hasWord(p, "winter")) s.style = Style::Ice;
    else if (hasWord(p, "candy") || hasWord(p, "sweet") || hasWord(p, "cute")) s.style = Style::Candy;
    else if (hasWord(p, "neon") || hasWord(p, "mix") || hasWord(p, "rainbow") || hasWord(p, "colorful")) s.style = Style::NeonMix;
    else if (hasWord(p, "classic") || hasWord(p, "simple")) s.style = Style::Classic;

    if (hasWord(p, "tiny")) s.seconds = 15;
    else if (hasWord(p, "very long") || hasWord(p, "extra long") || hasWord(p, "xl")) s.seconds = 120;
    else if (hasWord(p, "short")) s.seconds = 25;
    else if (hasWord(p, "medium")) s.seconds = 45;
    else if (hasWord(p, "long")) s.seconds = 75;

    auto toks = tokenize(p);
    for (size_t i = 0; i + 1 < toks.size(); i++) {
        if (toks[i].w == "seed" && toks[i + 1].num) s.seed = (uint32_t)toks[i + 1].v;
    }
    s.seconds = std::clamp(s.seconds, 5.f, 600.f);

    char buf[160];
    std::snprintf(buf, sizeof buf, "%s, difficulty %d/10, about %ds, seed %u",
        styleName(s.style), s.difficulty, (int)s.seconds, s.seed);
    return buf;
}

PromptPlan planFromPrompt(std::string const& prompt, Settings base) {
    PromptPlan plan;
    Settings& s = plan.settings;
    s = base;
    std::string p = lower(prompt);
    applyPromptKeywords(prompt, s);

    auto toks = tokenize(p);
    int n = (int)toks.size();

    // 1. modes, in the order they are written
    std::vector<int> modePos;
    std::vector<Section> secs;
    for (int i = 0; i < n; i++) {
        Mode m;
        if (!toks[i].num && modeFromWord(toks[i].w, m)) {
            Section sec;
            sec.mode = m;
            sec.speed = -1;
            sec.seconds = -1;
            sec.difficulty = s.difficulty;
            secs.push_back(sec);
            modePos.push_back(i);
        }
    }

    // nearest mode within `reach` tokens that still lacks the property (prefers the one after)
    auto nearest = [&](int pos, int reach, auto lacks) -> int {
        int best = -1, bestDist = reach + 1;
        for (int k = 0; k < (int)modePos.size(); k++) {
            if (!lacks(secs[k])) continue;
            int d = modePos[k] - pos;
            int dist = d >= 0 ? d : -d + 1; // a mode after the word wins a tie
            if (dist <= reach && dist < bestDist) { best = k; bestDist = dist; }
        }
        return best;
    };

    int globalSpeed = -1;
    bool totalGiven = false;
    std::vector<std::string> notes;

    // 2. durations and speeds
    for (int i = 0; i < n; i++) {
        if (toks[i].num) {
            if (i > 0 && toks[i - 1].w == "seed") continue;
            std::string unit = i + 1 < n && !toks[i + 1].num ? toks[i + 1].w : "";
            if (unit == "x") {
                int sp = speedFromMultiplier(toks[i].v);
                int k = nearest(i, 3, [](Section const& x) { return x.speed < 0; });
                if (k >= 0) secs[k].speed = sp; else globalSpeed = sp;
            } else if (int mult = unitSeconds(unit)) {
                float d = (float)(toks[i].v * mult);
                int k = nearest(i, 6, [](Section const& x) { return x.seconds < 0; });
                if (k >= 0) secs[k].seconds = d;
                else { s.seconds = std::clamp(d, 5.f, 600.f); totalGiven = true; }
            }
        } else {
            int sp = speedFromWord(toks[i].w);
            if (sp < 0) continue;
            // "double" / "triple" next to "speed" or a mode; "normal" is also a difficulty word
            int k = nearest(i, 3, [](Section const& x) { return x.speed < 0; });
            if (k >= 0) secs[k].speed = sp; else globalSpeed = sp;
        }
    }
    (void)totalGiven;

    // 3. fill in what the prompt did not say
    int d = s.difficulty;
    int defaultSpeed = globalSpeed >= 0 ? globalSpeed : (d <= 4 ? 1 : d <= 7 ? 2 : 3);
    if (secs.empty()) {
        plan.sections = presetSections(s);
        if (globalSpeed >= 0) for (auto& sec : plan.sections) sec.speed = globalSpeed;
    } else {
        float specified = 0;
        int unset = 0;
        for (auto const& sec : secs) { if (sec.seconds >= 0) specified += sec.seconds; else unset++; }
        float each = 6;
        if (unset > 0 && s.seconds > specified) each = std::max(5.f, (s.seconds - specified) / unset);
        for (auto& sec : secs) {
            if (sec.seconds < 0) sec.seconds = each;
            if (sec.speed < 0) sec.speed = defaultSpeed;
        }
        plan.sections = secs;
    }

    // 4. colours
    plan.theme = presetTheme(s.style);
    std::vector<Color> picked;
    std::vector<std::string> colorNames;
    for (auto const& tok : toks) {
        for (auto const& nc : COLORS) {
            if (tok.w == nc.name) { picked.push_back(nc.c); colorNames.push_back(nc.name); }
        }
    }
    if (!picked.empty()) {
        plan.theme.bg = scaled(picked[0], 0.55f);
        plan.theme.ground = scaled(picked[0], 0.8f);
        plan.theme.block = luminance(picked[0]) > 170 ? Color{30, 30, 60} : Color{255, 255, 255};
        if (picked.size() > 1) plan.theme.hazard = picked[1];
        else plan.theme.hazard = luminance(picked[0]) > 90 ? Color{255, 255, 255} : Color{255, 80, 80};
    }

    // 5. say what was understood
    static const char* SPEEDS[] = {"0.5x", "1x", "2x", "3x", "4x"};
    std::string text = fmt_plan_header(s);
    for (size_t i = 0; i < plan.sections.size(); i++) {
        auto const& sec = plan.sections[i];
        char buf[80];
        std::snprintf(buf, sizeof buf, "%s%ds %s at %s", i ? " > " : "", (int)std::lround(sec.seconds),
            modeName(sec.mode), SPEEDS[std::clamp(sec.speed, 0, 4)]);
        text += buf;
        if (text.size() > 600) { text += " ..."; break; }
    }
    if (!colorNames.empty()) {
        text += ". Colours: ";
        for (size_t i = 0; i < colorNames.size(); i++) text += (i ? ", " : "") + colorNames[i];
    }
    plan.summary = text;
    return plan;
}

Result generate(Request const& req) {
    Gen g;
    g.rng.seed(req.seed);
    g.theme = req.theme;

    int x = (int)std::ceil(req.startBlock);
    if (x <= 0) x = 8; // a little runway at the very start of a level

    if (req.applyTheme) {
        float tx = x - 1.5f;
        g.colorTrigger(tx, 12, CH_BG, req.theme.bg, 0.3f);
        g.colorTrigger(tx, 13, CH_GROUND, req.theme.ground, 0.3f);
        g.colorTrigger(tx, 14, CH_GROUND2, req.theme.ground, 0.3f);
        g.colorTrigger(tx, 15, CH_BLOCK, req.theme.block, 0);
        g.colorTrigger(tx, 16, CH_HAZARD, req.theme.hazard, 0);
    }

    bool first = true;
    Mode prev = Mode::Cube;
    int prevSpeed = 1;
    int index = 0;
    for (Section sec : req.sections) {
        sec.speed = std::clamp(sec.speed, 0, 4);
        sec.difficulty = std::clamp(sec.difficulty, 1, 10);
        sec.seconds = std::clamp(sec.seconds, 2.f, 120.f);

        x += g.transition(x, first, prev, prevSpeed, sec);
        int n = std::max(30, (int)std::lround(sec.seconds * SPEED_BPS[sec.speed]));

        if (req.applyTheme && index > 0) {
            Color base = req.theme.cycles ? rotated(req.theme.bg, index) : req.theme.bg;
            Color bg = index % 2 ? scaled(base, 0.6f) : base;
            g.colorTrigger((float)x, 12, CH_BG, bg, 0.5f);
        }
        if (req.applyTheme && req.theme.pulses) {
            for (int px = x + 4; px < x + n; px += 8)
                g.pulseTrigger((float)px, 13, CH_BG, scaled(req.theme.hazard, 0.5f));
        }
        g.section(x, n, sec);
        x += n;

        first = false;
        prev = sec.mode;
        prevSpeed = sec.speed;
        index++;
    }

    sanitize(g.out);

    Result res;
    res.endBlock = (float)x + 6;
    res.objs = std::move(g.out);
    return res;
}

} // namespace lb

#pragma once
// Pure C++ level generation. No Geode / cocos includes here on purpose, so this
// file can be compiled and tested on its own (see tests/gen_test.cpp).

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace lb {

constexpr float BLOCK = 30.f; // editor units per grid block

struct Color {
    int r = 255, g = 255, b = 255;
};

// One level object. Positions are in editor units (30 units = 1 block).
struct Obj {
    int id = 1;
    float x = 0, y = 0;
    float rot = 0;
    float scale = 1;
    bool flipX = false, flipY = false;
    int color = 0; // main colour channel, 0 = leave default
    // Any further raw "key,value" properties of the GD object string.
    std::vector<std::pair<int, std::string>> extra;
};

// Turns objects into the editor's object string ("1,ID,2,X,3,Y,...;").
std::string serialize(std::vector<Obj> const& objs);

enum class Mode { Cube, Ship, Ball, Ufo, Wave, Robot, Spider, Swing };

struct Section {
    Mode mode = Mode::Cube;
    int speed = 1;        // 0 = 0.5x, 1 = 1x, 2 = 2x, 3 = 3x, 4 = 4x
    int difficulty = 5;   // 1 (free) .. 10 (extreme)
    float seconds = 8;    // how long the section lasts at its speed
};

struct Theme {
    Color bg{40, 125, 255};
    Color ground{0, 102, 255};
    Color block{255, 255, 255};
    Color hazard{255, 255, 255};
    bool pulses = false; // background pulse triggers through the level
    bool saws = false;   // extra sawblades in open areas
    bool cycles = false; // background hue changes from section to section
};

enum class Style { Classic, HellDemon, NeonMix, WaveRush, SkyFlight, Toxic, Space, Sunset, Ice, Candy };
constexpr int STYLE_COUNT = 10;
char const* styleName(Style s);

struct Settings {
    Style style = Style::Classic;
    int difficulty = 5;     // 1..10
    float seconds = 45;     // total length
    uint32_t seed = 1;
};

struct Request {
    std::vector<Section> sections;
    Theme theme;
    bool applyTheme = true;
    uint32_t seed = 1;
    float startBlock = 0; // x (in blocks) where the first section begins
};

struct Result {
    std::vector<Obj> objs;
    float endBlock = 0; // x (in blocks) where the generated part ends
};

// Blocks per second for a speed index.
float blocksPerSecond(int speed);

Theme presetTheme(Style style);
std::vector<Section> presetSections(Settings const& s);

// Reads plain words out of a prompt ("long hell wave level, extreme, fast")
// and adjusts the settings. Returns a short description of what it understood.
std::string applyPromptKeywords(std::string const& prompt, Settings& s);

// Everything the offline generator understood from a prompt.
struct PromptPlan {
    Settings settings;
    Theme theme;
    std::vector<Section> sections;
    std::string summary; // human readable, shown to the player
};

// Reads a prompt such as "10s fast wave then 8 second ship, red, hard, seed 7".
// Understands: game modes in the order written, a duration and speed per mode,
// a total length, difficulty words, style words, colours and a seed. Anything
// it does not name falls back to `base` and the style presets.
PromptPlan planFromPrompt(std::string const& prompt, Settings base);

Result generate(Request const& req);

// Helpers shared with the AI plan parser.
bool parseMode(std::string const& name, Mode& out);
bool parseHexColor(std::string const& hex, Color& out);
char const* modeName(Mode m);

} // namespace lb

#include <Geode/Geode.hpp>
#include <Geode/modify/EditorUI.hpp>
#include <Geode/ui/BasedButtonSprite.hpp>

#include "AIPopup.hpp"

using namespace geode::prelude;

// Adds the "AI" button next to undo / redo / delete in the level editor.
class $modify(AIEditorUI, EditorUI) {
    struct Fields {
        CCMenuItemSpriteExtra* aiButton = nullptr;
    };

    bool init(LevelEditorLayer* editorLayer) {
        if (!EditorUI::init(editorLayer)) return false;
        AIPopup::resetConversation();

        auto label = CCLabelBMFont::create("AI", "bigFont.fnt");
        auto sprite = CircleButtonSprite::create(label, CircleBaseColor::Pink, CircleBaseSize::Small);
        sprite->setScale(0.85f);
        auto button = CCMenuItemSpriteExtra::create(sprite, this, menu_selector(AIEditorUI::onAIButton));
        button->setID("ai-button"_spr);

        // Sit one step to the right of the trash button, in the same menu.
        auto anchor = m_trashBtn ? m_trashBtn : m_redoBtn;
        if (anchor && anchor->getParent()) {
            auto parent = anchor->getParent();
            float step = 40.f;
            if (m_trashBtn && m_redoBtn) {
                step = std::abs(m_trashBtn->getPositionX() - m_redoBtn->getPositionX());
            }
            button->setPosition(anchor->getPosition() + CCPoint{step, 0});
            parent->addChild(button);
            parent->updateLayout();
        } else {
            auto menu = CCMenu::create();
            menu->setPosition({0, 0});
            auto win = CCDirector::get()->getWinSize();
            button->setPosition({150.f, win.height - 22.f});
            menu->addChild(button);
            this->addChild(menu, 10);
        }
        m_fields->aiButton = button;
        return true;
    }

    void onAIButton(CCObject*) {
        if (auto popup = AIPopup::create(this)) popup->show();
    }

    // The editor hides its buttons while playtesting; follow along.
    void showUI(bool show) {
        EditorUI::showUI(show);
        if (auto button = m_fields->aiButton) button->setVisible(show);
    }
};

build/
build-*/
.vscode/
.idea/
*.geode

# AI Level Builder

Adds a pink **AI** button to the level editor, next to undo / redo / delete.

- **Generate** builds a level on your device: pick a style, difficulty and length, or just type something like `long hell wave level, extreme`. No account needed.
- **Ask AI** sends your request to Claude, which can build levels, add parts, recolour, and move, change or delete existing objects. It needs your own Claude API key (set it in this mod's settings).

Generated parts are added as one step, so a single undo removes them. Always playtest what you get.

cmake_minimum_required(VERSION 3.21)
set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if ("${CMAKE_SYSTEM_NAME}" STREQUAL "iOS" OR IOS)
    set(CMAKE_OSX_ARCHITECTURES "arm64")
else()
    set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64")
endif()
set(CMAKE_CXX_VISIBILITY_PRESET hidden)

project(AILevelBuilder VERSION 1.0.0)

file(GLOB SOURCES CONFIGURE_DEPENDS src/*.cpp)
add_library(${PROJECT_NAME} SHARED ${SOURCES})

if (NOT DEFINED ENV{GEODE_SDK})
    message(FATAL_ERROR "Unable to find Geode SDK! Please define GEODE_SDK environment variable to point to Geode")
else()
    message(STATUS "Found Geode: $ENV{GEODE_SDK}")
endif()

add_subdirectory($ENV{GEODE_SDK} ${CMAKE_CURRENT_BINARY_DIR}/geode)

setup_geode_mod(${PROJECT_NAME})
