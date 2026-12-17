"""freefall_status and freefall_wait_task: two MCP tools that save callers work.

freefall_status tells a caller the mode, whether a task runs and which models
freefall_run_task accepts, without taking or sending a screenshot (observe
does both). freefall_wait_task waits for a task to end instead of the caller
polling freefall_task_status in a loop, and says when it stopped waiting.

Offline: the fake app session from test_server, fake provider and decider.
"""

from __future__ import annotations

import asyncio
import json

from mcp.shared.memory import create_connected_server_and_client_session

from freefall import mcp as freefall_mcp
from freefall.mcp import build
from test_server import client, until


def body(result) -> dict:
    assert not result.isError, result.content
    assert all(part.type == "text" for part in result.content)  # never an image
    return json.loads(result.content[0].text)


def test_status_names_the_mode_and_models_without_a_screenshot():
    async def run():
        async with client() as (ws, s), create_connected_server_and_client_session(build(s)) as c:
            status = body(await c.call_tool("freefall_status", {}))
            assert status["mode"] == "dry-run" and status["label"] == "Listening"
            assert status["busy"] is False and status["screen_held"] is False
            assert status["provider"] == "fake" and status["decider"] == "fake"
            assert "fake" in status["providers"] and "fake" in status["deciders"]
            assert not any("key" in name.lower() for name in status)

    asyncio.run(run())


def test_status_says_busy_while_a_task_runs():
    async def run():
        async with client() as (ws, s), create_connected_server_and_client_session(build(s)) as c:
            await c.call_tool("freefall_run_task", {"text": "hello"})
            await until(ws, "computer.commands")
            assert body(await c.call_tool("freefall_status", {}))["busy"] is True
            await c.call_tool("freefall_stop", {})

    asyncio.run(run())


def test_wait_returns_when_the_task_ends(monkeypatch):
    monkeypatch.setattr(freefall_mcp, "WAIT_POLL_S", 0.01)

    async def run():
        async with client() as (ws, s), create_connected_server_and_client_session(build(s)) as c:
            key = body(await c.call_tool("freefall_run_task", {"text": "hello"}))["task_id"]
            await until(ws, "computer.commands")
            waiting = asyncio.create_task(c.call_tool("freefall_wait_task", {"id": key, "timeout_s": 60}))
            await asyncio.sleep(0.05)
            assert not waiting.done()  # still running: the call waits
            await c.call_tool("freefall_stop", {})
            status = body(await asyncio.wait_for(waiting, 10))
            assert status["task_id"] == key and status["outcome"] == "stopped"
            assert status["timed_out"] is False

    asyncio.run(run())


def test_wait_says_it_timed_out_while_the_task_still_runs(monkeypatch):
    monkeypatch.setattr(freefall_mcp, "WAIT_POLL_S", 0.01)

    async def run():
        async with client() as (ws, s), create_connected_server_and_client_session(build(s)) as c:
            key = body(await c.call_tool("freefall_run_task", {"text": "hello"}))["task_id"]
            await until(ws, "computer.commands")
            status = body(await c.call_tool("freefall_wait_task", {"id": key, "timeout_s": 1}))
            assert status["timed_out"] is True and status["outcome"] is None
            await c.call_tool("freefall_stop", {})

    asyncio.run(run())


def test_wait_on_an_unknown_task_is_an_error():
    async def run():
        async with client() as (ws, s), create_connected_server_and_client_session(build(s)) as c:
            result = await c.call_tool("freefall_wait_task", {"id": 999})
            assert result.isError
            assert "unknown task" in " ".join(p.text for p in result.content if getattr(p, "text", None))

    asyncio.run(run())
