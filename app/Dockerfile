FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY web.py writer.py ./
RUN useradd --uid 10001 --create-home app
USER app
EXPOSE 8000
CMD ["python", "-u", "web.py"]
