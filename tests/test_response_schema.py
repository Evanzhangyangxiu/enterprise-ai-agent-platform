"""统一响应模型的单元测试（不经过 HTTP，直接测 Pydantic 模型）。"""
from app.schemas.response import ApiResponse


def test_defaults_are_success():
    """默认值即成功语义：不传参数就是 code=0 / message=ok / data=None。"""
    response = ApiResponse[dict]()

    assert response.code == 0
    assert response.message == "ok"
    assert response.data is None


def test_custom_values_are_preserved():
    response = ApiResponse[dict](code=1001, message="业务校验失败", data={"a": 1})

    assert response.code == 1001
    assert response.message == "业务校验失败"
    assert response.data == {"a": 1}


def test_serialization_keeps_all_three_keys():
    """序列化后三个键一个都不能少，否则前端解析会出错。"""
    dumped = ApiResponse[dict](data={"status": "ok"}).model_dump()

    assert dumped == {"code": 0, "message": "ok", "data": {"status": "ok"}}
