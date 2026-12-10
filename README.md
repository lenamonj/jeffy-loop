<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/wordmark-dark.png">
  <img src="media/wordmark-light.png" alt="Jeffy Loop" width="420">
</picture>

[![Validate](https://img.shields.io/github/actions/workflow/status/lenamonj/jeffy-loop/validate.yml?style=for-the-badge&label=validate&logo=githubactions&logoColor=white)](https://github.com/lenamonj/jeffy-loop/actions/workflows/validate.yml)
[![Behavioural checks](https://img.shields.io/badge/dynamic/regex?url=https%3A%2F%2Fraw.githubusercontent.com%2Flenamonj%2Fjeffy-loop%2Fmain%2FREADME.md&search=count%3Achecks%20--%3E%5C*%5C*(%5Cd%2B)%20behavioural%20checks&replace=%241%2B%20per%20host&label=behavioural%20checks&style=for-the-badge&color=22C55E)](scripts/validate.sh)
[![Claude Code](https://img.shields.io/badge/Claude_Code-Harness-D97757?style=for-the-badge&logo=claude&logoColor=white)](https://claude.com/claude-code)
![Platform](https://img.shields.io/badge/Platform-Windows%20%7C%20Mac%20%7C%20Linux-0EA5E9?style=for-the-badge)
[![License: MIT](https://img.shields.io/badge/License-MIT-22C55E?style=for-the-badge)](LICENSE)

**[Quick Install](#quick-install)** &nbsp;·&nbsp; **[Usage](docs/usage.md)** &nbsp;·&nbsp; **[How it works](docs/how-it-works.md)** &nbsp;·&nbsp; **[RSI](docs/recursive-self-improvement.md)** &nbsp;·&nbsp; **[The receipts](evals/README.md)** &nbsp;·&nbsp; **[Headless](docs/headless.md)** &nbsp;·&nbsp; **[White paper](https://github.com/lenamonj/jeffy-loop/raw/main/docs/The-Jeffy-Loop.pdf)** &nbsp;·&nbsp; **[STE100 description](https://github.com/lenamonj/jeffy-loop/raw/main/docs/Jeffy-Loop-STE100.pdf)**

## A Claude Code loop that finds bugs in your repo, fixes them, and checks every fix before it commits. Maintainers have merged <!-- count:merged -->85<!-- /count --> of its patches.

</div>

The model writes the patch. The harness around it decides whether that patch can be trusted. Jeffy Loop is a verification harness for Claude Code: type `/jeffy` and it audits your codebase, finds a problem, fixes it, checks the fix, and commits the result locally, one task at a time. It keeps going until the codebase passes a fresh audit.

The harness is deliberately hard to fool. If a fix breaks your tests, the loop is told to revert it. The loop is told never to push, and the hook never pushes; keep push off its allowlist. A standard run counts as complete only when a fresh audit is clean, your tests pass again, and an adversarial review by a second AI agent with no part in the run signs off. The goal is fixes that survive scrutiny.

There is a real-world test for that. Anthropic fixed a security issue this loop found in claude-code-action, and closed the report as Resolved after we retested the fix. AWS fixed two panics on malformed input that this loop found in smithy-go and reported privately to AWS Security. Maintainers with no stake in this project have merged <!-- count:merged -->85<!-- /count --> of its pull requests, each filed from a local clone, into projects run by NVIDIA, Arm, Meta, Tesla, Google, Apple, Microsoft, Netflix, Apache, Palo Alto Networks, Oracle, IBM, HashiCorp, Cisco, Uber, Square, Cloudflare, Dropbox, Tencent, Capital One, Mozilla, Salesforce, and more. [See them all.](#independent-validation---the-receipts)

**Sending a fix upstream?** If you use Jeffy Loop to open pull requests on repositories you do not own, we strongly recommend running [housebroken](https://github.com/lenamonj/housebroken) (`pip install housebroken-cli`) alongside it. Jeffy proves the fix; housebroken gets it through the maintainer's door. It reads the project's AI policy first, checks that the finding is not already fixed or ruled intended, holds the pull request to one finding and the smallest diff, has a second model attack it, and refuses to file until every gate has passed. Every pull request this project has filed since housebroken shipped went through it.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/how-it-works.gif">
  <img src="media/how-it-works-light.gif" alt="A run: /jeffy audits the codebase, then fixes one finding per iteration with a check that ran and passed and a local commit, until a fresh audit is clean, the evaluator agrees and the tests pass." width="830">
</picture>

</div>

## The record

<div align="center">

<img src="media/seal-measured.png" alt="A gold foil seal pressed with the words: Jeffy would rather be measured than believed." width="180">

</div>

Jeffy was run against <!-- count:tested -->132<!-- /count --> open-source projects with no connection to this repository, each judged by its own test suite. Every one of these runs is published, failures included.

| Projects tested | Converged | Failed | PRs merged | PRs open | Issues filed |
|:---:|:---:|:---:|:---:|:---:|:---:|
| **<!-- count:tested -->132<!-- /count -->** | **<!-- count:converged -->103<!-- /count -->** | **<!-- count:failed -->28<!-- /count -->** | **<!-- count:merged -->85<!-- /count -->** | **<!-- count:prs-open -->10<!-- /count -->** | **<!-- count:issues -->3<!-- /count -->** |

**Converged:** the closing audit came back clean and the loop's adversarial evaluator, a fresh-context sub-agent, countersigned it, a standard this repository set and checks itself. That happened in <!-- count:converged -->103<!-- /count --> projects across <!-- count:languages -->13<!-- /count --> languages with no language-specific analyzer; all but five were countersigned, four predate the gate and one ran without it, and six carry a finding blocked at the close, named on its row. **Failed:** the run spent the budget declared before it started without converging, was stopped short of it by decision (thor), or, for libuv, was abandoned before it had one. That leaves PapaParse, an audit held to the same method rather than a loop run, which the receipts page counts as Fixed alongside the 103.

PRs merged counts every patch a maintainer merged, including patches from High hunts, shorter runs that leave no receipt and are not among the projects tested. PRs open and Issues filed count only the projects tested.

**[See every project, every patch, and every failure](evals/README.md)**

## Quick Install

You need [Claude Code](https://claude.com/claude-code), signed in once, and [git](https://git-scm.com/downloads). Each installer checks for everything else and asks before installing `jq`.

### Install Jeffy with pip

**Step 1.** Install the package.

```bash
pip install jeffy-loop
```

**Step 2.** Install Jeffy as a Claude Code skill.

```bash
jeffy install
```

---

### Install Jeffy with uv

You need [uv](https://docs.astral.sh/uv/getting-started/installation/). If you do not have it, `pip install uv` gets it.

**Step 1.** Install the package.

```bash
uv tool install jeffy-loop
```

**Step 2.** Install Jeffy as a Claude Code skill.

```bash
jeffy install
```

---

### Install Jeffy by cloning the repo locally

**Mac and Linux**

```bash
git clone https://github.com/lenamonj/jeffy-loop.git
cd jeffy-loop
./install.sh
```

**Windows PowerShell**

```powershell
git clone https://github.com/lenamonj/jeffy-loop.git
cd jeffy-loop
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

The `-ExecutionPolicy Bypass` form runs the installer on a machine where PowerShell scripts are disabled by default and changes no policy.

## Running Jeffy

Open Claude Code in the project you want to improve and type `/jeffy 10` into the session.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/running-jeffy.png">
  <img src="media/running-jeffy-light.png" alt="Five ways to start a run: /jeffy for ten iterations, /jeffy 5, /jeffy 12 with a focus directive, /jeffy 5 --highs for a High hunt, and /jeffy 10 --max-time 2h." width="830">
</picture>

</div>

Start a new session for each run, [so each run reads its state files with a clean context](docs/usage.md#use-several-short-runs-not-one-long-one).

A High hunt fixes only the Highs and stops at the first audit that finds none, so it is usually the faster run.

[Usage](docs/usage.md) covers every flag.

## What the engine enforces

Each rule is enforced by the iteration prompt, the state files or the Stop hook, and each can be checked in this repository. [How.](docs/how-it-works.md#what-the-engine-enforces)

| Rule | What it means |
|:---|:---|
| **A finding needs proof** | The loop must point at the defect and prove it with a check that runs. |
| **Three gates decide done** | A fresh audit with no High or Medium findings, an adversarial evaluator's countersignature, and a shell re-run of your tests. In one greenfield build in August 2026, before the gate was narrowed to the run's own changes, the evaluator was invoked 8 times and rejected 7. A High hunt skips the evaluator and never claims convergence. |
| **No convergence over unswept surface** | The Stop hook refuses to converge while any row of the public-surface checklist is unswept, and a row that names its battery reopens when its code changes. |
| **Lessons become checks** | A rule learned once binds every later iteration. The engine passes at least <!-- count:checks -->**545 behavioural checks**<!-- /count --> on each of Linux, Windows and macOS. [How the loop improves itself.](docs/how-it-works.md#the-loop-improves-the-loop) |

### Recursive self-improvement (RSI)

Jeffy runs almost the whole RSI cycle on its own engine. Pointed at its own repository under the same rules as any outside project, it finds a defect, writes the fix, proves it with a behavioural check that fails if the defect returns, and has a second agent try to reject the work; the engine that comes out audits the next round. From 1.29.0 it also names every refusal and run ending and keeps a fire log, so it can count which of its own rules do work. One step is left out on purpose: a human in the loop makes every final decision on what ships. The model itself never changes. [What RSI means here, and where it stops.](docs/recursive-self-improvement.md)

The improvement runs on a schedule, inside limits fixed in code. Every Monday a sandboxed review session reads the week's record of what went wrong in Jeffy and in [Housebroken](https://github.com/lenamonj/housebroken), traces each serious miss to the step where the work left its plan, and ends with a ranked list of what the next version should carry. Once a month a second session reviews the procedure itself and may rewrite that procedure's working sections; its ground rules and guardrails it can only propose. Beyond that it writes its review files, its incident analyses and a list of register events that code checks before loading. It cannot push, post, release or edit code, and code checks what it wrote before any of it is recorded. The procedure requires each new rule to come from a failure the record shows, and a person rules on every change to either tool. [How the scheduled review works, and the hole an independent read found in its sandbox before it ever ran.](docs/recursive-self-improvement.md#the-review-runs-on-a-schedule)

### <img src="media/seal-mark.png" width="30" alt="" align="absmiddle"> Trust model

| Question | Answer |
|:---|:---|
| **What runs** | One Stop hook, `skills/jeffy/hooks/stop-hook.sh`, plus the small library beside it in `skills/jeffy/hooks/lib/`. With no live Jeffy state file it exits at once and does nothing. |
| **What it can touch** | The loop acts through your Claude Code session with that session's permissions. Its no-push rule lives in the iteration prompt, so never allowlist push or force operations for it. [Usage](docs/usage.md#good-to-know), [Blast radius](SECURITY.md#blast-radius). |
| **What the installer writes** | Two skill folders under `~/.claude/skills` and one hook entry in `~/.claude/settings.json`. [Upgrading and removing them.](docs/usage.md#already-installed-upgrade) |
| **How to stop it** | `/cancel-jeffy` ends a run at any time. |

---

<div align="center">

<img src="media/receipt-sealed.jpg" alt="A receipt on an obsidian desk, sealed in terracotta wax pressed with the Jeffy Loop mark." width="830">

</div>

## Independent Validation - The Receipts

Each finding below was accepted by the project's own people: merged upstream by its maintainers, or reported privately and resolved by its security team.

<table>
  <tr>
    <th align="center">Merged or resolved by</th>
    <th align="left">Finding</th>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/anthropics.png" width="20" height="20" alt="" align="absmiddle"> Anthropic</td>
    <td><a href="https://github.com/anthropics/claude-code-action">claude-code-action</a> - security report resolved in 90 days<br>A security issue reported privately through their program was scored by their own security team and fixed. They asked us to retest, we confirmed the fix holds, and they closed the report as Resolved. The report is confidential, so its details are not published here</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/aws.png" width="20" height="20" alt="" align="absmiddle"> AWS</td>
    <td><a href="https://github.com/aws/smithy-go/pull/713">smithy-go #713</a> - event stream decoder, security report with the fix released in 11 days<br>A header whose value type byte was outside 0 to 9 hit a <code>panic</code> in the decoder, so one malformed frame from the wire panicked the client instead of returning a decode error<br><br><a href="https://github.com/aws/smithy-go/pull/713">smithy-go #713</a> - CBOR deserializer, security report with the fix released in 11 days<br>A 64-bit length from the wire was cast to <code>int</code> before use, so a length above <code>MaxInt64</code> turned negative: string and blob reads passed their bounds check and panicked, and skip, which had no check, left the offset negative so the next read panicked<br><br>Both were reported privately to AWS Security with reproductions and patches. AWS wrote its own fix for both and released it in smithy-go v1.28.2</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/NVIDIA.png" width="20" height="20" alt="" align="absmiddle"> NVIDIA</td>
    <td><a href="https://github.com/NVIDIA/go-nvml/pull/207">go-nvml #207</a> - merged in 12 days<br>The buffer handed to <code>dlinfo</code> for a library's directory was allocated with zero bytes, so the first <code>Path()</code> on a library opened by soname wrote past it and the next <code>dlclose</code> crashed<br><br><a href="https://github.com/NVIDIA/k8s-device-plugin/pull/2002">k8s-device-plugin #2002</a> - merged in 13 days<br>An empty <code>deviceListStrategy</code> list in the config file passed validation, and the container started with no GPU access and no error<br><br><a href="https://github.com/NVIDIA/nvidia-container-toolkit/pull/2108">nvidia-container-toolkit #2108</a> - merged in 11 days<br>A GPU id repeated in the visible devices request left an empty device in the list, and in CDI mode the container failed to start with an unresolvable device<br><br><a href="https://github.com/NVIDIA/go-nvml/pull/206">go-nvml #206</a> - merged in 30 days<br><code>Shutdown()</code> called <code>nvmlShutdown()</code> whether or not the library had loaded, so on a host without <code>libnvidia-ml.so.1</code> the shutdown paired with a failed <code>Init()</code> took the process down with a symbol lookup error instead of returning <code>ERROR_UNINITIALIZED</code></td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/ARM-software.png" width="20" height="20" alt="" align="absmiddle"> Arm</td>
    <td><a href="https://github.com/ARM-software/astc-encoder/pull/668">astc-encoder #668</a> - merged in 28 days<br>On F16C builds <code>float16_to_float(vint4)</code> packed the half-float codes with signed saturation, so every negative half decoded as NaN and a half-float normal map compressed differently on AVX2 than on SSE4.1</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/facebookresearch.png" width="20" height="20" alt="" align="absmiddle"> Meta</td>
    <td><a href="https://github.com/facebook/stylex/pull/1850">stylex #1850</a> - merged in 17 days<br><code>stylex.positionTry</code> emitted every declaration twice, one of them with the property name as its own value, and an RTL variant for every rule<br><br><a href="https://github.com/facebook/stylex/pull/1849">stylex #1849</a> - merged in 17 days<br>Configuring a custom <code>importSources</code> on the rollup plugin or unplugin narrowed the compile gate, so ordinary <code>@stylexjs/stylex</code> modules stopped reaching the compiler and the custom source was never transformed</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/teslamotors.png" width="20" height="20" alt="" align="absmiddle"> Tesla</td>
    <td><a href="https://github.com/teslamotors/vehicle-command/pull/479">vehicle-command #479</a> - merged in 15 days<br>The proxy read every client request body with no size limit, so any client that reached the listener could drive memory allocation without bound</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/google.png" width="20" height="20" alt="" align="absmiddle"> Google</td>
    <td><a href="https://github.com/google/brotli/pull/1539">brotli #1539</a> - merged in 80 days<br>In <code>BROTLI_STATIC_INIT_LAZY</code> mode nothing called <code>BrotliEncoderLazyStaticInit</code> or <code>BrotliDecoderLazyStaticInit</code>, so every encoder and decoder operation failed, and the one-shot <code>BrotliDecoderDecompress</code> never checked the <code>kLazyInitOk</code> flag at all<br><br><a href="https://github.com/google/brotli/pull/1538">brotli #1538</a> - merged in 80 days<br>Running <code>brotli -f -o F F</code> or <code>-d -f -o F F</code> with one file as both input and output emptied <code>F</code> via <code>O_TRUNC</code> before reading it, so compression compressed nothing and decompression unlinked the file<br><br><a href="https://github.com/google/snappy/pull/257">snappy #257</a> - merged in 1 day<br>Every release build compressed a 4 GiB input into a stream whose header claimed 0 bytes<br><br><a href="https://github.com/google/benchmark/pull/2294">benchmark #2294</a> - merged in 7 days<br>The complexity report gave its BigO coefficient in nanoseconds whatever time unit the benchmark declared<br><br><a href="https://github.com/google/brotli/pull/1537">brotli #1537</a> - merged in 45 days<br><code>brotli --rm</code> deleted its input and exited 0 after the output write had failed, because the only flush sat in a metadata copy whose failure returned silently; the close now flushes, reports the failure and keeps the input</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/apple.png" width="20" height="20" alt="" align="absmiddle"> Apple</td>
    <td><a href="https://github.com/apple/swift-log/pull/504">swift-log #504</a> - merged in 2 days<br>A documented no-op setter asserted instead<br><br><a href="https://github.com/apple/swift-log/pull/503">swift-log #503</a> - merged in 5 days<br>A handler implementing only <code>log(event:)</code> overflowed the stack on the SwiftLog 1.0 entry point<br><br><a href="https://github.com/apple/swift-protobuf/pull/2164">swift-protobuf #2164</a> - merged in 15 hours<br>The project's own CMake build of <code>protoc-gen-swift</code> had not compiled since June<br><br><a href="https://github.com/swiftlang/swift-format/pull/1286">swift-format #1286</a> - merged in 4 days<br>Formatting in place replaced the file, so a 0600 source came back 0644 and a read-only one lost its bit<br><br><a href="https://github.com/apple/swift-metrics/pull/244">swift-metrics #244</a> - merged in 4 days<br>The package's own test kit crashed on a repeated dimension name<br><br><a href="https://github.com/apple/swift-certificates/pull/317">swift-certificates #317</a> - merged in 16 days<br>A <code>/0</code> iPAddress name constraint matched nothing, so a CA barred from every IP address by <code>0.0.0.0/0</code> and <code>::/0</code> exclusions still verified a leaf with an IP SAN</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/microsoft.png" width="20" height="20" alt="" align="absmiddle"> Microsoft</td>
    <td><a href="https://github.com/microsoft/mimalloc/pull/1385">mimalloc #1385</a> - merged in 8 hours<br>The zeroing allocator returned uninitialized memory above the small-size threshold<br><br><a href="https://github.com/microsoft/snmalloc/pull/878">snmalloc #878</a> - merged in 2 hours<br>The header-only build recipe named a CMake target removed in 2021 and include paths that resolved nowhere<br><br><a href="https://github.com/microsoft/GSL/pull/1271">GSL #1271</a> - merged in 4 days<br>The documented conversion from an iterator to its <code>const_iterator</code> was an access error at every use<br><br><a href="https://github.com/microsoft/GSL/pull/1272">GSL #1272</a> - merged in 9 days<br><code>dyn_array_iterator</code> declared random access but had no relational operators, no <code>-&gt;</code> and no <code>n + it</code>, so <code>std::sort</code> over a <code>dyn_array</code> did not compile</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/Netflix.png" width="20" height="20" alt="" align="absmiddle"> Netflix</td>
    <td><a href="https://github.com/Netflix/zuul/pull/2213">zuul #2213</a> - merged in 17 days<br><code>HttpQueryParams.get</code> lower-cased the lookup key against names stored verbatim, so every query parameter with an uppercase letter in its name came back empty</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/apache.png" width="20" height="20" alt="" align="absmiddle"> Apache</td>
    <td><a href="https://github.com/apache/commons-text/pull/768">commons-text #768</a> - merged in 2 days<br>A <code>StringMatcher</code> overload forwarded the buffer end as its start<br><br><a href="https://github.com/apache/commons-csv/pull/633">commons-csv #633</a> - merged in 3 days<br>The record counter's Javadoc said headers were not counted while the constructor's header was<br><br><a href="https://github.com/apache/commons-lang/pull/1784">commons-lang #1784</a> - merged in 1 day<br><code>Fraction.add</code> and <code>subtract</code> overflowed on operands not in lowest terms, or returned them unreduced<br><br><a href="https://github.com/apache/commons-lang/pull/1783">commons-lang #1783</a> - merged in 1 day<br><code>MethodUtils.invokeMethod</code> threw on an instance of any non-public class, every JDK collection factory result included<br><br><a href="https://github.com/apache/commons-lang/pull/1787">commons-lang #1787</a> - merged in 6 hours<br><code>Fraction</code>'s zero shortcuts returned the other operand unreduced, and threw where the reduced result fits<br><br><a href="https://github.com/apache/commons-codec/pull/443">commons-codec #443</a> - merged in 9 days<br>The Git tree-id builder sorted entries by UTF-16 code units where Git sorts UTF-8 bytes, so a name outside the Basic Multilingual Plane gave a different id from <code>git write-tree</code><br><br><a href="https://github.com/apache/commons-io/pull/875">commons-io #875</a> - merged in 48 days<br><code>MemoryMappedFileInputStream.read()</code> returned 0xFF80 to 0xFFFF for every byte from 0x80 to 0xFF, outside the 0 to 255 that the <code>InputStream.read()</code> contract promises<br><br><a href="https://github.com/apache/commons-io/pull/877">commons-io #877</a> - merged in 48 days<br><code>FileWriterWithEncoding.Builder</code> seeded its encoder from the default Charset and <code>get()</code> threw when the Charset and the encoder disagreed, so the builder could write nothing but the platform default encoding</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/PaloAltoNetworks.png" width="20" height="20" alt="" align="absmiddle"> Palo Alto Networks</td>
    <td><a href="https://github.com/PaloAltoNetworks/docusaurus-openapi-docs/pull/1625">docusaurus-openapi-docs #1625</a> - merged in 31 days<br>A query or header parameter declared <code>explode: true</code> with a scalar value was enumerated as an object, so <code>status=available</code> went out as <code>status=</code> in the API explorer request and its code snippet, and a <code>null</code> header threw<br><br><a href="https://github.com/PaloAltoNetworks/docusaurus-openapi-docs/pull/1624">docusaurus-openapi-docs #1624</a> - merged in 31 days<br><code>clean-api-docs</code> deleted every <code>*.json</code> in the output directory and all of <code>schemas/</code>, so a hand-authored <code>_category_.json</code> went with the generated files<br><br><a href="https://github.com/PaloAltoNetworks/docusaurus-openapi-docs/pull/1626">docusaurus-openapi-docs #1626</a> - merged in 31 days<br>Every copy of the docs spelled the credential-persistence option <code>authPersistance</code> while the theme reads <code>authPersistence</code>, so a site set to <code>false</code> still wrote reader API keys and passwords to <code>sessionStorage</code></td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/oracle.png" width="20" height="20" alt="" align="absmiddle"> Oracle</td>
    <td><a href="https://github.com/oracle/macaron/pull/1466">macaron #1466</a> - merged in 3 days<br>The build spec dropped the JDK version read from the JAR whenever the artifact recorded no language version</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/IBM.png" width="20" height="20" alt="" align="absmiddle"> IBM</td>
    <td><a href="https://github.com/IBM/sarama/pull/3740">sarama #3740</a> - merged in 14 days<br>The round-robin balancer never returned when the topics map held a topic no consumer group member subscribed to<br><br><a href="https://github.com/IBM/fp-go/pull/236">fp-go #236</a> - merged in 10 hours<br>A provider graph that referred back to itself deadlocked the dependency injector forever with no diagnostic; it now reports the chain that closes the circle</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/hashicorp.png" width="20" height="20" alt="" align="absmiddle"> HashiCorp</td>
    <td><a href="https://github.com/hashicorp/hcl/pull/841">hcl #841</a> - merged in 18 days<br>hclwrite's <code>Expression.Variables</code> returned nothing for an object value and <code>RenameVariablePrefix</code> left its references untouched, so a rename tool silently missed every variable inside an object</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/cisco.png" width="20" height="20" alt="" align="absmiddle"> Cisco</td>
    <td><a href="https://github.com/cisco/libsrtp/pull/821">libsrtp #821</a> - merged in 4 days<br>Encrypted packets carrying no authentication tag failed to unprotect, because the key lookup stepped a full tag length back from the packet end to find the key identifier</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/uber.png" width="20" height="20" alt="" align="absmiddle"> Uber</td>
    <td><a href="https://github.com/uber/h3/pull/1235">h3 #1235</a> - merged in 39 days<br><code>gridRing</code> zeroed the caller's output buffer with a width computed from <code>k</code> before checking <code>k</code>, so a negative <code>k</code> became a size near 1.8e19 and the write ran off the end of the buffer; the domain check now runs first</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/square.png" width="20" height="20" alt="" align="absmiddle"> Square</td>
    <td><a href="https://github.com/square/kotlinpoet/pull/2380">kotlinpoet #2380</a> - merged in 4 days<br>String literals it emitted turned CRLF into LF, and raw strings in a constant context let newlines pick up indentation<br><br><a href="https://github.com/square/kotlinpoet/pull/2382">kotlinpoet #2382</a> - merged in 4 days<br>A class in the default package got a <code>ClassName</code> whose <code>toString()</code> threw<br><br><a href="https://github.com/square/kotlinpoet/pull/2391">kotlinpoet #2391</a> - merged in 19 days<br><code>trimTrailingNewLine()</code> rewrote the last <code>String</code> argument of any trailing placeholder, so <code>initializer("%S", "cheese
")</code> emitted a literal denoting <code>"cheese"</code> and nothing reported the change</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/cloudflare.png" width="20" height="20" alt="" align="absmiddle"> Cloudflare</td>
    <td><a href="https://github.com/cloudflare/circl/pull/700">circl #700</a> - merged in 1 day<br>The PKI marshal functions panicked on the library's own post-quantum keys instead of returning an error<br><br><a href="https://github.com/cloudflare/circl/pull/699">circl #699</a> - merged in 1 day<br>The hybrid KEM derived a different key pair from the same seed on a random subset of calls</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/JetBrains.png" width="20" height="20" alt="" align="absmiddle"> JetBrains</td>
    <td><a href="https://github.com/Kotlin/kotlinx-datetime/pull/650">kotlinx-datetime #650</a> - merged in 90 minutes<br>Deprecation quick-fixes pointed developers at the wrong replacement<br><br><a href="https://github.com/Kotlin/kotlinx-datetime/pull/649">kotlinx-datetime #649</a> - merged in 4 days<br>The Unicode pattern parser dropped the escaped quote inside a literal<br><br><a href="https://github.com/Kotlin/kotlinx-io/pull/521">kotlinx-io #521</a> - merged in 63 days<br>The temporary directory was an empty path whenever <code>TMPDIR</code> and <code>TMP</code> were unset, so every temporary file resolved against the filesystem root</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/nodejs.png" width="20" height="20" alt="" align="absmiddle"> Node.js</td>
    <td><a href="https://github.com/ada-url/ada/pull/1244">ada #1244</a> - merged in 12 minutes<br>The URL parser Node.js ships reported <code>host_end</code> one byte short</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/canonical.png" width="20" height="20" alt="" align="absmiddle"> Canonical (Ubuntu)</td>
    <td><a href="https://github.com/canonical/pebble/pull/938">pebble #938</a> - merged in 16 days<br>With more than one service or check, the metrics endpoint repeated each <code># HELP</code> and <code># TYPE</code> family and the Prometheus parser rejected the whole response<br><br><a href="https://github.com/canonical/pebble/pull/937">pebble #937</a> - merged in 43 days<br>Appending a layer that parsed but failed plan validation left the daemon's live layer list changed, because <code>slices.Insert</code> shifted the existing slice in place before validation ran; the insert now goes into a copy</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/dropbox.png" width="20" height="20" alt="" align="absmiddle"> Dropbox</td>
    <td><a href="https://github.com/dropbox/rust-brotli/pull/269">rust-brotli #269</a> - merged in 49 days<br>Concatenating an empty stream between two others aborted whenever the preceding stream ended at bit offset 7, and <code>catbrotli</code> panicked with no output<br><br><a href="https://github.com/dropbox/rust-brotli/pull/268">rust-brotli #268</a> - merged in 49 days<br>The README's concatenation recipe, <code>brotli -c -bare -catable</code>, was rejected by the CLI, which wrote nothing and exited 0, so a pipeline joined an empty part and the combined stream decoded to the first input alone<br><br><a href="https://github.com/dropbox/rust-brotli/pull/267">rust-brotli #267</a> - merged in 48 days<br>Under the <code>disallow_large_window_size</code> feature the distance histogram was sized 520 while every bound still read 544, so compressing ordinary text panicked with an index out of bounds</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/Tencent.png" width="20" height="20" alt="" align="absmiddle"> Tencent (WeChat)</td>
    <td><a href="https://github.com/Tencent/MMKV/pull/1700">MMKV #1700</a> - merged in 73 minutes<br>On an instance opened read-only, a <code>set()</code> that overwrote the only key of a single-process store wrote into the read-only mapping and the process died on the write fault (MMKV is the key-value store used in the WeChat app)</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/capitalone.png" width="20" height="20" alt="" align="absmiddle"> Capital One</td>
    <td><a href="https://github.com/capitalone/datacompy/pull/618">datacompy #618</a> - merged in 11 days<br>With <code>ignore_spaces=True</code>, <code>PandasCompare</code> assigned stripped join column values back to the frames the caller passed in, so after a comparison the caller's join key values had lost their leading and trailing whitespace<br><br><a href="https://github.com/capitalone/datacompy/pull/617">datacompy #617</a> - merged in 41 minutes<br>The HTML comparison report put the text report on the page unescaped, so a missing value printed as <code>&lt;NA&gt;</code> was not shown and any <code>&lt;</code>, <code>&gt;</code> or <code>&amp;</code> in the data was read as markup</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/mozilla.png" width="20" height="20" alt="" align="absmiddle"> Mozilla</td>
    <td><a href="https://github.com/mozilla/sccache/pull/2954">sccache #2954</a> - merged in 32 days<br>With <code>ignore_time_macros</code> off, a same-size edit to a header containing <code>__DATE__</code> or <code>__TIMESTAMP__</code> was served the old object because <code>result_matches</code> skipped the digest check, and the input file's <code>__TIMESTAMP__</code> was missing from the cache key</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/salesforce.png" width="20" height="20" alt="" align="absmiddle"> Salesforce</td>
    <td><a href="https://github.com/salesforce/tough-cookie/pull/688">tough-cookie #688</a> - merged in 16 days<br>A default <code>CookieJar</code> accepted <code>setCookie</code> for <code>http://local/</code> but <code>getCookieString</code> then threw a public suffix error for the same URL, and with <code>allowSpecialUseDomain: false</code> the same happened for <code>localhost</code>, <code>printer.local</code> and <code>dev.example</code></td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/SethMMorton.png" width="20" height="20" alt="" align="absmiddle"> natsort</td>
    <td><a href="https://github.com/SethMMorton/natsort/pull/196">natsort #196</a> - merged in 8 days<br>The locale sentinel meant to sort last was three ASCII bytes, so PyICU keys sorted after it (19 million PyPI downloads a month)</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/uuid-rs.png" width="20" height="20" alt="" align="absmiddle"> uuid-rs</td>
    <td><a href="https://github.com/uuid-rs/uuid/pull/907">uuid #907</a> - merged in 6 days<br>The UUIDv7 counter lost its top four bits to the version nibble (179 million crates.io downloads in the last 90 days)</td>
  </tr>
</table>

### Fixed upstream on our report

Each finding below was reproduced upstream, and the project shipped its own fix instead of merging ours.

<table>
  <tr>
    <th align="center">Fixed by</th>
    <th align="left">Finding</th>
    <th align="left">Report to fix</th>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/Shopify.png" width="20" height="20" alt="" align="absmiddle"> Shopify</td>
    <td><a href="https://github.com/Shopify/toxiproxy/pull/770">toxiproxy #770</a><br>A slicer toxic with the default attributes recursed until the daemon died with a stack overflow on the first byte through the proxy; a maintainer shipped his own guard and 400 validation in <a href="https://github.com/Shopify/toxiproxy/pull/774">#774</a> and closed ours as handled there</td>
    <td>30 days</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/cisco.png" width="20" height="20" alt="" align="absmiddle"> Cisco</td>
    <td><a href="https://github.com/cisco/libsrtp/issues/822">libsrtp #822</a><br>The autotools <code>configure</code> aborted on stock Ubuntu because pkg-config was forced static, so no OpenSSL build was possible; reported with either patch offered, and another contributor's <a href="https://github.com/cisco/libsrtp/pull/823">#823</a> citing the report was merged</td>
    <td>3 days</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/apache.png" width="20" height="20" alt="" align="absmiddle"> Apache</td>
    <td><a href="https://github.com/apache/casbin/issues/1752">casbin #1752</a><br>Set comparisons sorted live policy rows in place, so later <code>Enforce</code> calls returned the wrong answer; the maintainer closed the issue and our patch pointing at his own <a href="https://github.com/apache/casbin/commit/071dce14">commit</a>, which drops the sort for a counting map</td>
    <td>8 days</td>
  </tr>
  <tr>
    <td align="center"><img src="https://github.com/google.png" width="20" height="20" alt="" align="absmiddle"> Google</td>
    <td><a href="https://github.com/google/osv-scanner/issues/3107">osv-scanner #3107</a><br>Vulnerability grouping was order dependent: a record that only linked two existing groups when it arrived last left them split, so one alias could appear in two groups of a scan; the maintainer rewrote the grouper around a union-find in his own <a href="https://github.com/google/osv-scanner/pull/3114">pull request</a>, resolving the issue</td>
    <td>16 days</td>
  </tr>
</table>

**[Contributor agreements signed](CONTRIBUTING.md#agreements-signed-for-upstream-work)**

## Documentation

| Page | What it covers |
|:---|:---|
| [Usage](docs/usage.md) | Flags, rounds and budgets, [High hunt](docs/usage.md#high-hunt), scoped mode, cancelling, [upgrading](docs/usage.md#already-installed-upgrade), uninstalling, and what to know before a first run |
| [How it works](docs/how-it-works.md) | The run lifecycle, what the engine enforces, the full rule set, what a converged stop looks like, and how the loop improves itself |
| [Recursive self-improvement](docs/recursive-self-improvement.md) | What RSI means in Jeffy: the cycle it runs on its own engine, the step a human in the loop keeps, the guardrails, and what it is not |
| [Recursive self-learning](docs/recursive-self-improvement.md#recursive-self-learning) | A mistake is allowed once: the standard both tools are held to after a miss, the records it runs on with an example from each, and how each record feeds the next |
| [The scheduled review](docs/recursive-self-improvement.md#the-review-runs-on-a-schedule) | The weekly and monthly reviews that apply that standard: what the unattended session may read, write and run, what code checks after it, and the two times the sandbox was seen red before its first run |
| [Headless runs](docs/headless.md) | Running budgeted rounds unattended from bash or PowerShell |
| [The receipts](evals/README.md) | Every open-source target with its outcome, the merged patches, the greenfield builds |
| [Contributing](CONTRIBUTING.md) | The validator and the review bar |
| [White paper](https://github.com/lenamonj/jeffy-loop/raw/main/docs/The-Jeffy-Loop.pdf) | For readers new to agent loops: how loops got here, every rule from first principles, and what this method still cannot do |
| [STE100 description](https://github.com/lenamonj/jeffy-loop/raw/main/docs/Jeffy-Loop-STE100.pdf) | Description and operation in ASD-STE100 Simplified Technical English: the components, the start, the audit, the fix cycle, and the end of a run, in three pages |

## License

MIT
