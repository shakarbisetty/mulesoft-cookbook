"""A stand-in for the Part 15 Mule tool, for trying the IDE wiring without a Mule runtime.

It is NOT the Mule flow. It serves one MCP tool, get-order-status, over Streamable
HTTP at http://127.0.0.1:8081/mcp, with the same name, description and argument
schema as ai-agents/mcp-server-basics, and three made-up orders. Use it to see what
an MCP client lists and sends. Then point the same client config at your Mule app.

    pip install mcp jsonschema
    python order_status_stand_in.py            # the description from Part 15
    python order_status_stand_in.py --vague    # a vague description, to compare
"""
import json, sys
import jsonschema
import uvicorn
import mcp.types as types
from mcp.server.lowlevel import Server

GOOD = ("Look up the current status and estimated delivery date of one order, by order id. "
        "Read-only. Use it when a customer asks where an order is. It does not change the order.")
VAGUE = "Gets order data."

SCHEMA = {
    "type": "object",
    "properties": {"orderId": {"type": "string", "pattern": "^ORD-[0-9]{4,10}$",
                   "description": "The order id exactly as the customer gave it, for example ORD-7741"}},
    "required": ["orderId"],
    "additionalProperties": False,
}
ORDERS = {
    "ORD-7741": {"orderId": "ORD-7741", "status": "in transit", "estimatedDelivery": "2026-12-23",
                 "lastUpdated": "2026-12-21T08:14:00Z", "itemCount": 2},
    "ORD-7742": {"orderId": "ORD-7742", "status": "delivered", "estimatedDelivery": "2026-12-18",
                 "lastUpdated": "2026-12-18T15:02:00Z", "itemCount": 1},
    "ORD-7743": {"orderId": "ORD-7743", "status": "processing", "estimatedDelivery": "2026-12-29",
                 "lastUpdated": "2026-12-22T09:40:00Z", "itemCount": 4},
}


async def list_tools(ctx, params):
    return types.ListToolsResult(tools=[types.Tool(
        name="get-order-status",
        description=VAGUE if "--vague" in sys.argv else GOOD,
        input_schema=SCHEMA)])


async def call_tool(ctx, params):
    name, arguments = params.name, params.arguments or {}
    print("tools/call", json.dumps({"tool": name, "arguments": arguments}), flush=True)

    def result(text, is_error):
        return types.CallToolResult(content=[types.TextContent(type="text", text=text)], is_error=is_error)

    if name != "get-order-status":
        return result(f"No tool named {name}.", True)
    try:
        jsonschema.validate(arguments, SCHEMA)
    except jsonschema.ValidationError as e:
        return result(f"The arguments were refused: {e.message}. "
                      "Send orderId as a string like ORD-7741 and nothing else.", True)
    order = ORDERS.get(arguments["orderId"])
    if order is None:
        return result(f"No order {arguments['orderId']} was found. Check the order id with the customer. "
                      "Do not retry with the same id.", True)
    return result(json.dumps(order, separators=(",", ":")), False)


app = Server("orders-stand-in", version="1.0.0", on_list_tools=list_tools, on_call_tool=call_tool)

if __name__ == "__main__":
    uvicorn.run(app.streamable_http_app(streamable_http_path="/mcp", json_response=True, stateless_http=True),
                host="127.0.0.1", port=8081, log_level="warning")
