from __future__ import annotations

import json

import pytest
from beekeepy.communication import Request, RequestCommunicator, Response

from test_tools.__private.remote_node import RemoteNode

PUBLIC_KEY = "02" + "ab" * 32
NODE_ID = "03" + "cd" * 32
CONNECTION_COUNTS = {
    "handshaking_connection_count": 1,
    "closing_connection_count": 2,
    "terminating_connection_count": 3,
    "connection_count": 4,
}


@pytest.fixture
def node(monkeypatch: pytest.MonkeyPatch) -> RemoteNode:
    """Node answering `network_node_api.get_info` as hived 1.28.10 does."""

    def send(_: RequestCommunicator, request: Request) -> Response:
        assert request.body is not None
        call = json.loads(request.body)
        result = {
            "listening_on": "127.0.0.1:2001",
            "node_public_key": PUBLIC_KEY,
            "node_id": NODE_ID,
            "firewalled": "unknown",
            **CONNECTION_COUNTS,
        }
        answer = {"jsonrpc": "2.0", "id": call["id"], "result": result}
        return Response(status_code=200, headers={}, body=json.dumps(answer))

    monkeypatch.setattr(RequestCommunicator, "_send", send)
    return RemoteNode(http_endpoint="http://127.0.0.1:1")


def test_get_info_decodes_the_connection_counts_of_hived_1_28_10(node: RemoteNode) -> None:
    # ACT
    info = node.api.network_node.get_info()

    # ASSERT
    assert info.node_id == NODE_ID
    assert {name: getattr(info, name) for name in CONNECTION_COUNTS} == CONNECTION_COUNTS
