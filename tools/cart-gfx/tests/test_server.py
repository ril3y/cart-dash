import asyncio
import json
import sys
from pathlib import Path

from conftest import REAL_ROOT, TOOL

EXPECTED = {"gfx_status", "render_view", "make_mask", "remove_background", "text_check", "list_recipes", "rerender"}


def test_server_registers_tools():
    import server
    tools = asyncio.run(server.mcp.list_tools())
    assert {t.name for t in tools} == EXPECTED
    rv = next(t for t in tools if t.name == "render_view")
    assert {"view", "state", "seed", "variants", "layer"} <= set(rv.inputSchema["properties"])


def test_server_speaks_mcp_over_stdio():
    """Start the real server the way Claude Code does and list its tools."""
    from mcp import ClientSession, StdioServerParameters
    from mcp.client.stdio import stdio_client

    async def go():
        params = StdioServerParameters(command=sys.executable, args=[str(TOOL / "server.py")])
        async with stdio_client(params) as (r, w):
            async with ClientSession(r, w) as s:
                await s.initialize()
                return {t.name for t in (await s.list_tools()).tools}

    assert asyncio.run(go()) == EXPECTED


def test_project_mcp_json_points_at_venv():
    cfg = json.loads((REAL_ROOT / ".mcp.json").read_text())
    entry = cfg["mcpServers"]["cart-gfx"]
    assert Path(entry["command"]).name.startswith("python") and ".venv" in entry["command"]
    assert entry["args"][0].endswith("tools/cart-gfx/server.py")
