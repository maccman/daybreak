# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp==1.30.0"]
# ///
"""Exercise the bundled stdio server against an open, samples-only debug app. See docs/MCP.md."""

import asyncio
import os
from pathlib import Path

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


async def main():
    home = Path(os.environ["DAYBREAK_TEST_HOME"])
    assert home.is_absolute() and (home / "Library/Application Support/Daybreak/inbox-v2.sqlite").is_file()
    command = Path(__file__).resolve().parents[1] / "build/Daybreak.app/Contents/Resources/daybreak"
    if b"DAYBREAK_TEST_HOME" not in (command.parents[1] / "MacOS/Daybreak").read_bytes():
        raise RuntimeError("Build the debug app before running this script.")
    server = StdioServerParameters(command=str(command), args=["mcp"], env={"DAYBREAK_TEST_HOME": str(home)})
    async with stdio_client(server) as streams, ClientSession(*streams) as client:
        hello = await client.initialize()
        print(hello.serverInfo.name, hello.protocolVersion)
        await client.send_ping()
        tools = await client.list_tools()
        assert {t.name for t in tools.tools} == {
            "list_accounts", "list_conversations", "read_conversation", "update_conversation",
            "list_contacts", "search_contacts", "upsert_contact", "delete_contact"
        }

        async def call(name, **params):
            result = await client.call_tool(name, params)
            assert not result.isError, result.content[0].text
            return result.structuredContent

        grants = await call("list_accounts")
        samples = [{"account": "samples", "mailbox": "Samples", "access": "Read and update"}]
        if grants["contacts_access"] != "Off" or grants["accounts"] != samples:
            raise RuntimeError("Use a samples-only debug home with Read and update enabled.")
        assert (await client.call_tool("list_contacts", {})).isError
        page = await call("list_conversations", account="samples")
        rows = {row["subject"]: row["id"] for row in page["conversations"]}
        assert "Marketing budget" not in rows
        invoice = dict(account="samples", id=rows["November invoice"])
        receipt = dict(account="samples", id=rows["Receipt for your subscription"])
        thread = await call("read_conversation", **invoice)
        assert [post["from"] for post in thread["messages"]] == ["anna@pine.example"] * 2
        assert "Maya" not in str(thread) and "Finance" not in str(thread)
        change = dict(**invoice, version=thread["version"], operation_id="invoice-v1",
                      add_tag="billing", note="Anna needs the original invoice number. Check the PDF before replying.",
                      suggested_reply="Hi Anna, we can keep the original invoice number. I’ll check the name on the PDF and send it over.")
        attempted = await client.call_tool("update_conversation", {**change, "to": "other@example.org"})
        assert attempted.isError
        result = await call("update_conversation", **change)
        assert result["status"] in ("applied", "already_applied")
        retry = await call("update_conversation", **change)
        assert retry["status"] == "already_applied"
        current = await call("read_conversation", **invoice)
        assert current["tags"] == ["billing"] and current["has_suggestion"]
        assert change["note"] not in str(current) and change["suggested_reply"] not in str(current)
        bill = await call("read_conversation", **receipt)
        await call("update_conversation", **receipt, version=bill["version"], operation_id="receipt-v1", archive=True)
        assert (await call("read_conversation", **receipt))["bucket"] == "Archive"
        delta = await call("list_conversations", account="samples", cursor=page["cursor"])
        if result["status"] == "applied":
            assert invoice["id"] in [row["id"] for row in delta["conversations"]]
        assert not (await call("list_conversations", account="samples", cursor=delta["cursor"]))["conversations"]
        print("Verified customer context, recipient rejection, local tag, note, suggestion, retry, archive and polling.")


if __name__ == "__main__":
    asyncio.run(main())
