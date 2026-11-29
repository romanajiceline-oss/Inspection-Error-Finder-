import base64
import io
import os
from typing import List, Literal, Optional
import fitz
from fastapi import FastAPI, File, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from google import genai
from google.genai import types
from PIL import Image, ImageDraw
from pydantic import BaseModel, Field

app = FastAPI(title="Inspection Report Scanner API")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

client = genai.Client(api_key=os.environ.get("GEMINI_API_KEY"))

ErrorKind = Literal["LOW", "HIGH", "MISSING", "UNCERTAIN"]


class DimensionFinding(BaseModel):
    dimension_label: str = Field(description="Dimension name or ID on the report")
    is_ref: bool = Field(description="True if this is a REF dimension to ignore")
    min_value: Optional[float] = Field(description="Black printed MIN limit")
    max_value: Optional[float] = Field(description="Black printed MAX limit")
    operator_blue_reading: Optional[float] = Field(
        description="Blue handwritten operator reading; null if blank or unreadable"
    )
    ocr_uncertain: bool = Field(
        description="True if handwriting is unclear, ambiguous, or uncertain"
    )
    box_ymin: Optional[int] = Field(default=None, description="0-1000 top")
    box_xmin: Optional[int] = Field(default=None, description="0-1000 left")
    box_ymax: Optional[int] = Field(default=None, description="0-1000 bottom")
    box_xmax: Optional[int] = Field(default=None, description="0-1000 right")


class PageExtractionResult(BaseModel):
    findings: List[DimensionFinding]


class ErrorItemOut(BaseModel):
    dimension_label: str
    error_type: ErrorKind
    min_value: Optional[float]
    max_value: Optional[float]
    operator_reading: Optional[float]


class ErrorPageOut(BaseModel):
    report_name: str
    page_number: int
    errors: List[ErrorItemOut]
    marked_image_base64: str


class BatchScanResponse(BaseModel):
    total_pages_scanned: int
    error_pages_count: int
    error_pages: List[ErrorPageOut]


@app.get("/health")
def health_check():
    return {"status": "ok"}


def file_to_page_images(filename: str, data: bytes) -> List[Image.Image]:
    ext = os.path.splitext(filename.lower())[1]
    images: List[Image.Image] = []
    if ext == ".pdf":
        doc = fitz.open(stream=data, filetype="pdf")
        for page in doc:
            pix = page.get_pixmap(dpi=200)
            img = Image.open(io.BytesIO(pix.tobytes("png"))).convert("RGB")
            images.append(img)
        doc.close()
    else:
        img = Image.open(io.BytesIO(data)).convert("RGB")
        images.append(img)
    return images


def classify_finding(f: DimensionFinding) -> Optional[ErrorKind]:
    if f.is_ref:
        return None
    if f.ocr_uncertain or f.min_value is None or f.max_value is None:
        return "UNCERTAIN"
    if f.operator_blue_reading is None:
        return "MISSING"
    if f.operator_blue_reading < f.min_value:
        return "LOW"
    if f.operator_blue_reading > f.max_value:
        return "HIGH"
    return None


def draw_red_circles_copy(
    original_img: Image.Image, findings_with_err: List[tuple]
) -> str:
    marked = original_img.copy()
    draw = ImageDraw.Draw(marked)
    w, h = marked.size

    for finding, _err_type in findings_with_err:
        if None in (finding.box_ymin, finding.box_xmin, finding.box_ymax, finding.box_xmax):
            continue
        x0 = max(0, int((finding.box_xmin / 1000.0) * w))
        y0 = max(0, int((finding.box_ymin / 1000.0) * h))
        x1 = min(w, int((finding.box_xmax / 1000.0) * w))
        y1 = min(h, int((finding.box_ymax / 1000.0) * h))

        pad_x = max(4, int((x1 - x0) * 0.12))
        pad_y = max(4, int((y1 - y0) * 0.15))
        draw.ellipse(
            [
                max(0, x0 - pad_x),
                max(0, y0 - pad_y),
                min(w, x1 + pad_x),
                min(h, y1 + pad_y),
            ],
            outline=(220, 20, 20),
            width=max(3, int(min(w, h) * 0.003)),
        )

    buf = io.BytesIO()
    marked.save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode("utf-8")


def analyze_page(img: Image.Image) -> PageExtractionResult:
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=92)
    img_bytes = buf.getvalue()

    prompt = """
    Analyze this engineering inspection report page carefully.
    Rules:
    1. Black printed text shows dimension labels and MIN / MAX specification limits.
    2. Blue handwritten text shows operator readings.
    3. Mark is_ref=true for any REF dimension so it is ignored.
    4. Extract min_value, max_value, and blue operator_blue_reading (null if blank/missing).
    5. Set ocr_uncertain=true whenever handwriting is unclear, ambiguous, or uncertain.
       Never guess or force a reading when uncertain.
    6. Provide normalized 0-1000 bounding boxes (box_ymin, box_xmin, box_ymax, box_xmax)
       around the blue reading cell (or blank reading cell if missing).
    """

    response = client.models.generate_content(
        model="gemini-2.5-flash",
        contents=[
            types.Part.from_bytes(data=img_bytes, mime_type="image/jpeg"),
            prompt,
        ],
        config=types.GenerateContentConfig(
            response_mime_type="application/json",
            response_schema=PageExtractionResult,
            temperature=0.0,
        ),
    )

    if response.parsed:
        return response.parsed
    return PageExtractionResult.model_validate_json(response.text)


@app.post("/scan-batch", response_model=BatchScanResponse)
async def scan_batch(files: List[UploadFile] = File(...)):
    total_pages = 0
    error_pages: List[ErrorPageOut] = []

    for upload in files:
        content = await upload.read()
        pages = file_to_page_images(upload.filename or "report", content)

        for idx, page_img in enumerate(pages, start=1):
            total_pages += 1
            extraction = analyze_page(page_img)

            page_errors = []
            for item in extraction.findings:
                err_kind = classify_finding(item)
                if err_kind is not None:
                    page_errors.append((item, err_kind))

            if page_errors:
                marked_b64 = draw_red_circles_copy(page_img, page_errors)
                error_pages.append(
                    ErrorPageOut(
                        report_name=upload.filename or "report",
                        page_number=idx,
                        errors=[
                            ErrorItemOut(
                                dimension_label=f.dimension_label,
                                error_type=err_kind,
                                min_value=f.min_value,
                                max_value=f.max_value,
                                operator_reading=f.operator_blue_reading,
                            )
                            for f, err_kind in page_errors
                        ],
                        marked_image_base64=marked_b64,
                    )
                )

    return BatchScanResponse(
        total_pages_scanned=total_pages,
        error_pages_count=len(error_pages),
        error_pages=error_pages,
    )
