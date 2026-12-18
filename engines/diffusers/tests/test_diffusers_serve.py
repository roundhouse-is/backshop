import asyncio
import base64
from contextlib import nullcontext
from importlib.machinery import SourceFileLoader
import json
from pathlib import Path
import sys
import tempfile
import types
import unittest


REPO_ROOT = Path(__file__).resolve().parents[3]
SERVE_PATH = REPO_ROOT / "engines" / "diffusers" / "bin" / "rh-diffusers-serve"


class _FakePILImage:
    def __init__(self, size=(256, 256), bands=("R", "G", "B")):
        self.size = size
        self._bands = bands

    def getbands(self):
        return self._bands

    def convert(self, mode):
        bands = ("R", "G", "B", "A") if mode == "RGBA" else ("R", "G", "B")
        return _FakePILImage(self.size, bands)

    def save(self, buf, format="PNG"):
        w, h = self.size
        buf.write(f"PNG:{w}x{h}".encode("ascii"))


class _FakeForm(dict):
    def __init__(self, items):
        super().__init__()
        self._items = items
        for k, v in items:
            self[k] = v

    def multi_items(self):
        return list(self._items)


class _FakeUpload:
    def __init__(self, data: bytes):
        self._data = data

    async def read(self) -> bytes:
        return self._data


class _FakeRequest:
    def __init__(self, *, json_body=None, form_items=None, headers=None):
        self._json = json_body
        self._form_items = form_items or []
        self.headers = headers or {}

    async def json(self):
        return self._json

    async def form(self):
        return _FakeForm(self._form_items)


class _FakeHTTPException(Exception):
    def __init__(self, status_code: int, detail: str):
        super().__init__(detail)
        self.status_code = status_code
        self.detail = detail


def _load_serve_module():
    loaded_pipelines = []

    class _BasePipe:
        calls = []

        @classmethod
        def from_pretrained(cls, model_dir, **kwargs):
            loaded_pipelines.append((cls.__name__, model_dir, kwargs))
            return cls()

        def enable_model_cpu_offload(self):
            return None

        def to(self, _dev):
            return self

    class Flux2KleinPipeline(_BasePipe):
        def __call__(
            self,
            *,
            prompt="",
            image=None,
            mask_image=None,
            width=1024,
            height=1024,
            num_images_per_prompt=1,
            num_inference_steps=None,
            guidance_scale=None,
            strength=None,
            generator=None,
            **kwargs,
        ):
            Flux2KleinPipeline.calls.append(
                {
                    "prompt": prompt,
                    "image": image,
                    "mask_image": mask_image,
                    "width": width,
                    "height": height,
                    "num_images_per_prompt": num_images_per_prompt,
                    "num_inference_steps": num_inference_steps,
                    "guidance_scale": guidance_scale,
                    "strength": strength,
                    "generator": generator,
                }
            )
            return types.SimpleNamespace(
                images=[_FakePILImage((width, height)) for _ in range(num_images_per_prompt)]
            )

    class QwenImage21Pipeline(Flux2KleinPipeline):
        pass

    diffusers_mod = types.ModuleType("diffusers")
    diffusers_mod.Flux2KleinPipeline = Flux2KleinPipeline
    diffusers_mod.QwenImage21Pipeline = QwenImage21Pipeline
    diffusers_mod.DiffusionPipeline = Flux2KleinPipeline
    diffusers_mod.StableAudioPipeline = Flux2KleinPipeline

    class _Generator:
        def __init__(self, dev):
            self.dev = dev
            self.seed = None

        def manual_seed(self, seed):
            self.seed = seed
            return self

    torch_mod = types.ModuleType("torch")
    torch_mod.bfloat16 = "bf16"
    torch_mod.Generator = _Generator
    torch_mod.inference_mode = lambda: nullcontext()
    torch_mod.is_tensor = lambda _v: False

    class _FastAPI:
        def __init__(self, title=""):
            self.title = title
            self.routes = {}

        def get(self, path):
            def _dec(fn):
                self.routes[("GET", path)] = fn
                return fn

            return _dec

        def post(self, path):
            def _dec(fn):
                self.routes[("POST", path)] = fn
                return fn

            return _dec

        def delete(self, path):
            def _dec(fn):
                self.routes[("DELETE", path)] = fn
                return fn

            return _dec

    fastapi_mod = types.ModuleType("fastapi")
    fastapi_mod.FastAPI = _FastAPI
    fastapi_mod.HTTPException = _FakeHTTPException
    fastapi_mod.Request = _FakeRequest

    class _JSONResponse:
        def __init__(self, content, status_code=200, headers=None):
            self.content = content
            self.status_code = status_code
            self.headers = headers or {}

    class _Response:
        def __init__(self, content, media_type="", headers=None):
            self.content = content
            self.media_type = media_type
            self.headers = headers or {}

    class _StreamingResponse:
        def __init__(self, content, media_type="", headers=None):
            self.content = content
            self.media_type = media_type
            self.headers = headers or {}

    fastapi_resp_mod = types.ModuleType("fastapi.responses")
    fastapi_resp_mod.JSONResponse = _JSONResponse
    fastapi_resp_mod.Response = _Response
    fastapi_resp_mod.StreamingResponse = _StreamingResponse

    pil_image_mod = types.ModuleType("PIL.Image")

    def _open(bio):
        try:
            text = bio.getvalue().decode("ascii")
        except UnicodeDecodeError as exc:
            raise OSError("cannot identify image file") from exc
        if not text.startswith("FAKE:") or "x" not in text.split(":", 1)[1]:
            raise OSError("cannot identify image file")
        w, h = text.split(":", 1)[1].split("x", 1)
        return _FakePILImage((int(w), int(h)))

    pil_image_mod.Image = _FakePILImage
    pil_image_mod.open = _open

    pil_mod = types.ModuleType("PIL")
    pil_mod.Image = pil_image_mod

    uvicorn_mod = types.ModuleType("uvicorn")
    uvicorn_mod.run = lambda *a, **kw: None

    sys.modules["diffusers"] = diffusers_mod
    sys.modules["torch"] = torch_mod
    sys.modules["fastapi"] = fastapi_mod
    sys.modules["fastapi.responses"] = fastapi_resp_mod
    sys.modules["PIL"] = pil_mod
    sys.modules["PIL.Image"] = pil_image_mod
    sys.modules["uvicorn"] = uvicorn_mod

    loader = SourceFileLoader("rh_diffusers_serve_testmod", str(SERVE_PATH))
    mod = types.ModuleType(loader.name)
    loader.exec_module(mod)
    return mod, loaded_pipelines, Flux2KleinPipeline


class DiffusersServeTests(unittest.TestCase):
    def test_resolve_edit_size_preserves_aspect_and_bounds_area(self):
        mod, _, _ = _load_serve_module()
        # Explicit size wins.
        self.assertEqual(mod.resolve_edit_size("512x768", (3024, 4032), "1024x1024"), (512, 768))
        # Large portrait photo fits inside 1024x1024 budget while keeping 3:4 aspect.
        w, h = mod.resolve_edit_size("auto", (3024, 4032), "1024x1024")
        self.assertEqual(w % 16, 0)
        self.assertEqual(h % 16, 0)
        self.assertLessEqual(w * h, 1024 * 1024)
        self.assertAlmostEqual(w / h, 3024 / 4032, delta=0.05)
        # Small 2:1 image preserves aspect rather than squaring at 64x64.
        w2, h2 = mod.resolve_edit_size(None, (32, 16), "1024x1024")
        self.assertEqual((w2, h2), (128, 64))

    def test_load_uses_model_index_pipeline_class(self):
        mod, loaded, _ = _load_serve_module()
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "model_index.json").write_text(
                json.dumps({"_class_name": "Flux2KleinPipeline"}), encoding="utf-8"
            )
            st = mod.ServerState(tmp, "flux2-klein-4b", "model", "1024x1024")
            self.assertEqual(st.resolved_kind, "image")
            self.assertEqual(st.pipeline_class, "Flux2KleinPipeline")
            st.load()
            self.assertIsNone(st.load_error)
            self.assertEqual(loaded[-1][0], "Flux2KleinPipeline")

    def test_edits_and_variations_handlers(self):
        mod, _, pipe_cls = _load_serve_module()
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "model_index.json").write_text(
                json.dumps({"_class_name": "Flux2KleinPipeline"}), encoding="utf-8"
            )
            st = mod.ServerState(tmp, "flux2-klein-4b", "model", "1024x1024")
            st.load()
            app = mod.build_app(st)
            edits_fn = app.routes[("POST", "/v1/images/edits")]
            vars_fn = app.routes[("POST", "/v1/images/variations")]

            # Multi-image edit with omitted size preserves primary image aspect ratio.
            req = _FakeRequest(
                form_items=[
                    ("prompt", "recolor sky"),
                    ("image[]", _FakeUpload(b"FAKE:1200x600")),
                    ("image[]", _FakeUpload(b"FAKE:600x600")),
                    ("mask", _FakeUpload(b"FAKE:1200x600")),
                    ("n", "2"),
                    ("num_inference_steps", "4"),
                    ("guidance_scale", "3.5"),
                    ("seed", "99"),
                ]
            )
            res = asyncio.run(edits_fn(req))
            self.assertEqual(len(res.content["data"]), 2)
            call = pipe_cls.calls[-1]
            self.assertEqual(len(call["image"]), 2)
            self.assertIsNotNone(call["mask_image"])
            self.assertEqual((call["width"], call["height"]), (1200, 608))
            self.assertAlmostEqual(call["width"] / call["height"], 2.0, delta=0.05)
            self.assertEqual(call["num_inference_steps"], 4)
            self.assertEqual(call["generator"].seed, 99)

            decoded = base64.b64decode(res.content["data"][0]["b64_json"])
            self.assertEqual(decoded, f"PNG:{call['width']}x{call['height']}".encode("ascii"))

            # Variation rejects prompt and serves single image with explicit size.
            bad_req = _FakeRequest(
                form_items=[("prompt", "nope"), ("image", _FakeUpload(b"FAKE:256x256"))]
            )
            with self.assertRaises(_FakeHTTPException) as ctx:
                asyncio.run(vars_fn(bad_req))
            self.assertEqual(ctx.exception.status_code, 400)

            var_req = _FakeRequest(
                form_items=[
                    ("image", _FakeUpload(b"FAKE:512x512")),
                    ("size", "256x512"),
                ]
            )
            var_res = asyncio.run(vars_fn(var_req))
            self.assertEqual(len(var_res.content["data"]), 1)
            self.assertEqual(pipe_cls.calls[-1]["width"], 256)
            self.assertEqual(pipe_cls.calls[-1]["height"], 512)

            # Strict pipeline accepting **kwargs must NOT receive Qwen-only output_resolution or
            # implicit variation prompt when neither is in its signature.
            class _StrictPipe:
                def __call__(self, *, image=None, width=1024, height=1024, num_images_per_prompt=1, **kwargs):
                    if kwargs:
                        raise TypeError(f"unexpected kwargs: {sorted(kwargs)}")
                    return types.SimpleNamespace(
                        images=[_FakePILImage((width, height)) for _ in range(num_images_per_prompt)]
                    )

            st.pipe = _StrictPipe()
            strict_var = _FakeRequest(form_items=[("image", _FakeUpload(b"FAKE:256x256"))])
            strict_res = asyncio.run(vars_fn(strict_var))
            self.assertEqual(len(strict_res.content["data"]), 1)

            # Malformed numeric fields and invalid images raise HTTP 400 rather than 500.
            for bad_items in [
                [("prompt", "edit"), ("image", _FakeUpload(b"CORRUPT"))],
                [("prompt", "edit"), ("image", _FakeUpload(b"FAKE:256x256")), ("n", "notanint")],
                [("prompt", "edit"), ("image", _FakeUpload(b"FAKE:256x256")), ("steps", "0")],
                [("prompt", "edit"), ("image", _FakeUpload(b"FAKE:256x256")), ("seed", "xyz")],
                [("prompt", "edit"), ("image", _FakeUpload(b"FAKE:256x256")), ("strength", "1.5")],
            ]:
                with self.assertRaises(_FakeHTTPException) as bad_ctx:
                    asyncio.run(edits_fn(_FakeRequest(form_items=bad_items)))
                self.assertEqual(bad_ctx.exception.status_code, 400)

    def test_videos_create_edit_and_audio_reference_kwargs(self):
        mod, _, _ = _load_serve_module()
        diffusers_mod = sys.modules["diffusers"]
        fake_mp4 = b"\x00\x00\x00\x18ftypisom\x00\x00\x00\x02isom"

        def _fake_export(frames, path, fps=24):
            Path(path).write_bytes(fake_mp4)

        def _fake_load_video(path):
            raw = Path(path).read_bytes()
            if raw == b"BADVIDEO":
                raise ValueError("corrupt mp4 container")
            return [_FakePILImage((64, 64)), _FakePILImage((64, 64))]

        diffusers_mod.utils = types.SimpleNamespace(
            export_to_video=_fake_export,
            load_video=_fake_load_video,
        )
        captured = []

        class _VideoPipe:
            def __call__(
                self,
                *,
                prompt="",
                mode=None,
                width=64,
                height=64,
                num_frames=4,
                video=None,
                mask=None,
                last_frame=None,
                reference_images=None,
                frame_images=None,
                audio_url=None,
                generator=None,
            ):
                captured.append(
                    {
                        "prompt": prompt,
                        "mode": mode,
                        "width": width,
                        "height": height,
                        "num_frames": num_frames,
                        "video": video,
                        "mask": mask,
                        "last_frame": last_frame,
                        "reference_images": reference_images,
                        "frame_images": frame_images,
                        "audio_url": audio_url,
                        "generator": generator,
                    }
                )
                return types.SimpleNamespace(frames=[[_FakePILImage((width, height))]])

        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "model_index.json").write_text(
                json.dumps({"_class_name": "WanPipeline"}), encoding="utf-8"
            )
            st = mod.ServerState(tmp, "wan-2.2", "model", "64x64")
            st.pipe = _VideoPipe()
            st.resolved_kind = "video"
            st.ready.set()
            app = mod.build_app(st)
            edits_fn = app.routes[("POST", "/v1/videos/edits")]

            img_b64 = base64.b64encode(b"FAKE:64x64").decode("ascii")
            mask_b64 = base64.b64encode(b"FAKE:64x64").decode("ascii")
            req = _FakeRequest(
                json_body={
                    "prompt": "replace sky",
                    "mode": "inpaint",
                    "size": "64x64",
                    "fps": 4,
                    "num_frames": 4,
                    "video": "data:video/mp4;base64,AAAA",
                    "mask": f"data:image/png;base64,{mask_b64}",
                    "last_frame": f"data:image/png;base64,{img_b64}",
                    "reference_images": [f"data:image/png;base64,{img_b64}"],
                    "frame_images": [{"timestamp_ms": 0, "image": f"data:image/png;base64,{img_b64}"}],
                    "audio_url": "data:audio/wav;base64,UklGRg==",
                    "seed": 17,
                },
                headers={"prefer": "wait=30"},
            )
            res = asyncio.run(edits_fn(req))
            self.assertEqual(res.content["status"], "completed")
            self.assertTrue(res.content.get("thumbnail_b64"))
            self.assertEqual(
                base64.b64decode(res.content["thumbnail_b64"]), b"PNG:64x64"
            )
            call = captured[-1]
            self.assertEqual(call["mode"], "inpaint")
            self.assertEqual(len(call["video"]), 2)
            self.assertEqual(call["video"][0].size, (64, 64))
            self.assertEqual(call["mask"].size, (64, 64))
            self.assertEqual(call["last_frame"].size, (64, 64))
            self.assertEqual(len(call["reference_images"]), 1)
            self.assertEqual(len(call["frame_images"]), 1)
            self.assertEqual(call["frame_images"][0].size, (64, 64))
            self.assertEqual(call["audio_url"], b"RIFF")

            # Malformed video upload raises clean HTTP 400.
            bad_vid_req = _FakeRequest(
                json_body={
                    "prompt": "broken",
                    "mode": "inpaint",
                    "size": "64x64",
                    "video": "data:video/mp4;base64," + base64.b64encode(b"BADVIDEO").decode("ascii"),
                },
                headers={"prefer": "wait"},
            )
            with self.assertRaises(_FakeHTTPException) as bv_ctx:
                asyncio.run(edits_fn(bad_vid_req))
            self.assertEqual(bv_ctx.exception.status_code, 400)

            # Multipart /v1/videos/edits extraction (streaming spooled upload path)
            mp_req = _FakeRequest(
                form_items=[
                    ("prompt", "remove background"),
                    ("mode", "inpaint"),
                    ("size", "64x64"),
                    ("fps", "4"),
                    ("num_frames", "4"),
                    ("video", _FakeUpload(b"MP4BYTES")),
                    ("mask", _FakeUpload(b"FAKE:64x64")),
                    ("last_frame", _FakeUpload(b"FAKE:64x64")),
                    ("frame_images[]", _FakeUpload(b"FAKE:64x64")),
                    ("audio", _FakeUpload(b"WAVBYTES")),
                ],
                headers={"content-type": "multipart/form-data", "prefer": "wait"},
            )
            mp_res = asyncio.run(edits_fn(mp_req))
            self.assertEqual(mp_res.content["status"], "completed")
            mp_call = captured[-1]
            self.assertEqual(mp_call["mode"], "inpaint")
            self.assertEqual(len(mp_call["video"]), 2)
            self.assertEqual(mp_call["mask"].size, (64, 64))
            self.assertEqual(mp_call["last_frame"].size, (64, 64))
            self.assertEqual(len(mp_call["reference_images"]), 1)
            self.assertEqual(mp_call["audio_url"], b"WAVBYTES")

    def test_video_requires_real_encoder_no_fake_mp4_fallback(self):
        mod, _, _ = _load_serve_module()
        sys.modules["diffusers"].utils = types.SimpleNamespace()

        class _SimpleVideoPipe:
            def __call__(self, *, prompt="", width=64, height=64, num_frames=4, generator=None):
                return types.SimpleNamespace(frames=[[_FakePILImage((width, height))]])

        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "model_index.json").write_text(
                json.dumps({"_class_name": "WanPipeline"}), encoding="utf-8"
            )
            st = mod.ServerState(tmp, "wan-2.2", "model", "64x64")
            st.pipe = _SimpleVideoPipe()
            st.resolved_kind = "video"
            st.ready.set()
            app = mod.build_app(st)
            create_fn = app.routes[("POST", "/v1/videos")]
            with self.assertRaises(_FakeHTTPException) as ctx:
                asyncio.run(
                    create_fn(
                        _FakeRequest(
                            json_body={"prompt": "test", "size": "64x64", "fps": 4, "num_frames": 4},
                            headers={"prefer": "wait"},
                        )
                    )
                )
            self.assertEqual(ctx.exception.status_code, 500)
            self.assertIn("no real MP4 encoder", ctx.exception.detail)

    def test_video_bounds_jobs_supports_remix_rejects_unsupported_and_streams_cancel(self):
        import threading
        import time

        mod, _, _ = _load_serve_module()
        fake_mp4 = b"\x00\x00\x00\x18ftypisom\x00\x00\x00\x02isom"
        sys.modules["diffusers"].utils = types.SimpleNamespace(
            export_to_video=lambda _frames, path, fps=24: Path(path).write_bytes(fake_mp4),
            load_video=lambda _path: [_FakePILImage((64, 64))],
        )

        class _LimitedVideoPipe:
            def __init__(self):
                self.scheduler = types.SimpleNamespace(config={})
                self.calls = []
                self.entered = threading.Event()
                self.allow_step2 = threading.Event()

            def __call__(
                self,
                *,
                prompt="",
                width=64,
                height=64,
                num_frames=4,
                num_inference_steps=None,
                strength=None,
                video=None,
                callback_on_step_end=None,
                generator=None,
            ):
                self.calls.append(
                    {
                        "prompt": prompt,
                        "strength": strength,
                        "video": video,
                        "flow_shift": self.scheduler.config.get("flow_shift"),
                    }
                )
                if callable(callback_on_step_end):
                    callback_on_step_end(self, 0, 1000, {})
                    if prompt.startswith("slow-cancel"):
                        self.entered.set()
                        self.allow_step2.wait(timeout=2.0)
                        callback_on_step_end(self, 1, 500, {})
                return types.SimpleNamespace(frames=[[_FakePILImage((width, height))]])

        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "model_index.json").write_text(
                json.dumps({"_class_name": "WanPipeline"}), encoding="utf-8"
            )
            pipe = _LimitedVideoPipe()
            st = mod.ServerState(tmp, "wan-2.2", "model", "64x64")
            st.pipe = pipe
            st.resolved_kind = "video"
            st.ready.set()
            app = mod.build_app(st)
            create_fn = app.routes[("POST", "/v1/videos")]
            get_fn = app.routes[("GET", "/v1/videos/{job_id}")]
            edits_fn = app.routes[("POST", "/v1/videos/edits")]
            extend_fn = app.routes[("POST", "/v1/videos/extensions")]
            remix_fn = app.routes[("POST", "/v1/videos/{job_id}/remix")]
            delete_fn = app.routes[("DELETE", "/v1/videos/{job_id}")]

            # 0. Non-stream default POST /v1/videos returns immediate 202 and completes asynchronously.
            async def _run_default_202():
                r202 = await create_fn(
                    _FakeRequest(
                        json_body={"prompt": "async default", "size": "64x64", "fps": 4, "num_frames": 4}
                    )
                )
                self.assertEqual(r202.status_code, 202)
                jid = r202.content["id"]
                for _ in range(100):
                    polled = get_fn(jid)
                    if polled.content["status"] == "completed":
                        return polled.content
                    await asyncio.sleep(0.01)
                self.fail("async 202 video job never completed")

            polled_done = asyncio.run(_run_default_202())
            self.assertEqual(polled_done["status"], "completed")

            # 1. Unsupported mode/mask/extend raises HTTP 400 rather than silently dropping.
            with self.assertRaises(_FakeHTTPException) as bad_ctx:
                asyncio.run(
                    edits_fn(
                        _FakeRequest(
                            json_body={
                                "prompt": "inpaint",
                                "mode": "inpaint",
                                "size": "64x64",
                                "mask": "data:image/png;base64,"
                                + base64.b64encode(b"FAKE:64x64").decode("ascii"),
                            }
                        )
                    )
                )
            self.assertEqual(bad_ctx.exception.status_code, 400)

            with self.assertRaises(_FakeHTTPException) as ext_ctx:
                asyncio.run(extend_fn(_FakeRequest(json_body={"prompt": "extend missing video", "size": "64x64"})))
            self.assertEqual(ext_ctx.exception.status_code, 400)

            # 2. Bounded OrderedDict (max 4 retained finished jobs) + Prefer: wait sync mode.
            ids = []
            for i in range(6):
                r = asyncio.run(
                    create_fn(
                        _FakeRequest(
                            json_body={
                                "prompt": f"clip {i}",
                                "size": "64x64",
                                "fps": 4,
                                "num_frames": 4,
                                "flow_shift": 5.0,
                                "strength": 0.75,
                                "seed": 100 + i,
                            },
                            headers={"prefer": "wait"},
                        )
                    )
                )
                ids.append(r.content["id"])
            self.assertEqual(len(st.video_jobs), 4)
            self.assertNotIn(ids[0], st.video_jobs)
            self.assertNotIn(ids[1], st.video_jobs)
            self.assertEqual(pipe.calls[-1]["flow_shift"], 5.0)
            self.assertEqual(pipe.calls[-1]["strength"], 0.75)

            # 3. Remix endpoint looks up `source_video_id` bytes and passes decoded frames.
            remix_res = asyncio.run(
                remix_fn(
                    ids[-1],
                    _FakeRequest(
                        json_body={
                            "prompt": "remix snow",
                            "size": "64x64",
                            "fps": 4,
                            "num_frames": 4,
                        },
                        headers={"prefer": "wait"},
                    ),
                )
            )
            self.assertEqual(remix_res.content["status"], "completed")
            self.assertEqual(len(pipe.calls[-1]["video"]), 1)

            # 4. SSE streaming progress + cooperative DELETE cancellation.
            async def _run_sse_cancel():
                stream_resp = await create_fn(
                    _FakeRequest(
                        json_body={
                            "prompt": "slow-cancel",
                            "size": "64x64",
                            "fps": 4,
                            "num_frames": 4,
                            "steps": 2,
                            "stream": True,
                        }
                    )
                )
                self.assertEqual(stream_resp.media_type, "text/event-stream")
                pipe.entered.wait(timeout=2.0)
                active_id = next(reversed(st.video_jobs))
                del_res = delete_fn(active_id)
                self.assertTrue(del_res.content["deleted"])
                pipe.allow_step2.set()
                chunks = []
                async for ch in stream_resp.content:
                    chunks.append(ch.decode("utf-8"))
                return "".join(chunks)

            sse_text = asyncio.run(_run_sse_cancel())
            self.assertIn('"status": "in_progress"', sse_text)
            self.assertIn('"status": "cancelled"', sse_text)

            # 5. SSE disconnect sets cancel_event, and live jobs never evict -> excess gets 429.
            async def _run_sse_disconnect_and_queue_cap():
                pipe.entered.clear()
                pipe.allow_step2.clear()
                s_resp = await create_fn(
                    _FakeRequest(
                        json_body={
                            "prompt": "slow-cancel-disconnect",
                            "size": "64x64",
                            "fps": 4,
                            "num_frames": 4,
                            "steps": 2,
                            "stream": True,
                        }
                    )
                )
                gen = s_resp.content
                first_chunk = await gen.__anext__()
                first_ev = json.loads(first_chunk.decode("utf-8").split("data:", 1)[1].strip())
                self.assertEqual(first_ev["status"], "in_progress")
                pipe.entered.wait(timeout=2.0)
                disc_id = first_ev["id"]
                await gen.aclose()
                self.assertTrue(st.video_jobs[disc_id]["cancel_event"].is_set())
                pipe.allow_step2.set()
                for _ in range(100):
                    if st.video_jobs[disc_id].get("finished_at") is not None:
                        break
                    await asyncio.sleep(0.01)

                # Fill active queue to MAX_RETAINED_VIDEO_JOBS (4) without releasing them.
                st.video_jobs.clear()
                pipe.allow_step2.clear()
                for j in range(mod.MAX_RETAINED_VIDEO_JOBS):
                    r = await create_fn(
                        _FakeRequest(
                            json_body={"prompt": f"slow-cancel-{j}", "size": "64x64", "fps": 4, "num_frames": 4}
                        )
                    )
                    self.assertEqual(r.status_code, 202)
                with self.assertRaises(_FakeHTTPException) as q_ctx:
                    await create_fn(
                        _FakeRequest(
                            json_body={"prompt": "overflow", "size": "64x64", "fps": 4, "num_frames": 4}
                        )
                    )
                self.assertEqual(q_ctx.exception.status_code, 429)
                self.assertEqual(len(st.video_jobs), mod.MAX_RETAINED_VIDEO_JOBS)
                pipe.allow_step2.set()

            asyncio.run(_run_sse_disconnect_and_queue_cap())


if __name__ == "__main__":
    unittest.main()
