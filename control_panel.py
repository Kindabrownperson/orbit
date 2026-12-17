"""Launch the local workflow panel with python3 control_panel.py."""
from concurrent.futures import ThreadPoolExecutor
from datetime import date
import json
from xml.etree import ElementTree
from html import escape
from pathlib import Path
from tempfile import TemporaryDirectory

from workflows import NODES, WORKFLOWS, Settings, execution_order, run_workflow


def paint_chart(canvas, svg):
    """Draw the project SVG primitives at the current panel size."""
    canvas.delete("all")
    _, _, width, height = map(float, svg.get("viewBox").split())
    scale = min(canvas.winfo_width() / width, canvas.winfo_height() / height)
    left = (canvas.winfo_width() - width * scale) / 2
    def x(value):
        return left + float(value) * scale
    def y(value):
        return float(value) * scale

    for element in svg:
        tag = element.tag.split("}")[-1]
        a = element.attrib
        if tag == "text":
            canvas.create_text(x(a["x"]), y(a["y"]), anchor="sw", text=element.text,
                               font=("Helvetica", -max(1, round(float(a["font-size"]) * scale))),
                               fill=a["fill"])
        elif tag == "rect":
            px, py = x(a.get("x", 0)), y(a.get("y", 0))
            canvas.create_rectangle(px, py, px + y(a["width"]), py + y(a["height"]),
                                    fill=a["fill"], outline="")
        elif tag == "circle":
            px, py, r = x(a["cx"]), y(a["cy"]), y(a["r"])
            canvas.create_oval(px-r, py-r, px+r, py+r, fill=a["fill"], outline="")
        elif tag == "line":
            canvas.create_line(x(a["x1"]), y(a["y1"]), x(a["x2"]), y(a["y2"]), fill=a["stroke"])
        elif tag == "polyline":
            points = [tuple(map(float, pair.split(","))) for pair in a["points"].split()]
            if len(points) >= 2:
                coords = [v for px, py in points for v in (x(px), y(py))]
                dash = a.get("stroke-dasharray", "none")
                canvas.create_line(*coords, fill=a["stroke"], width=y(a["stroke-width"]),
                                   dash=() if dash == "none" else tuple(map(int, dash.split())))


def browser_view():
    """Recalculate and open a self-contained local view of both charts."""
    import subprocess
    import sys
    import webbrowser

    settings = Settings()
    page = settings.output_dir / "market_dashboard.html"
    sections = []
    with TemporaryDirectory() as directory:
        from dataclasses import replace
        settings = replace(settings, output_dir=Path(directory))
        for label, target in [("Futures forecast", "forecast_chart"), ("Stock returns", "bell_chart")]:
            try:
                chart, _ = run_workflow(target, settings)
                svg = Path(chart).read_text(encoding="utf-8")
                sections.append(svg[svg.index("<svg"):])
            except Exception as exc:
                sections.append(f"<h2>{label}</h2><p>{escape(str(exc))}</p>")
                print(f"{label}: {exc}", flush=True)
    from sql_workspace import build_workspace
    page.write_text(build_workspace(settings.database, sections, settings.as_of), encoding="utf-8")
    print(f"Open this page in your browser: {page.as_uri()}", flush=True)
    if sys.platform == "darwin":
        subprocess.run(["open", str(page)], check=False)
    else:
        webbrowser.open(page.as_uri())


def main():
    import tkinter as tk
    from tkinter import ttk
    from tkinter.scrolledtext import ScrolledText

    root = tk.Tk()
    root.title("Market workflows")
    pane = ttk.Frame(root, padding=16)
    pane.pack(fill="both", expand=True)
    defaults = Settings()
    fields = {}
    for col, (key, label) in enumerate([("contract", "Contract"), ("as_of", "Through date"),
                                        ("draws", "Draws"), ("days", "Sessions"), ("seed", "Seed")]):
        ttk.Label(pane, text=label).grid(row=0, column=col, sticky="w")
        value = tk.StringVar(value=str(getattr(defaults, key)))
        ttk.Entry(pane, textvariable=value, width=16).grid(row=1, column=col, sticky="ew")
        fields[key] = value
    charts = ttk.Frame(pane)
    charts.grid(row=6, column=0, columnspan=5, sticky="nsew")
    charts.rowconfigure(0, weight=1)
    plots = {}
    chart_data = {}
    startup = (("Futures forecast", "forecast_chart"), ("Stock returns", "bell_chart"))

    def redraw(target):
        if target in chart_data:
            paint_chart(plots[target], chart_data[target])

    for col, (label, target) in enumerate(startup):
        charts.columnconfigure(col, weight=1, uniform="plots")
        canvas = tk.Canvas(charts, width=450, height=240, background="#fcfcfa", highlightthickness=0)
        canvas.grid(row=0, column=col, sticky="nsew")
        canvas.create_text(12, 16, anchor="w", text="Loading " + label.lower() + "…")
        canvas.bind("<Configure>", lambda event, t=target: redraw(t))
        plots[target] = canvas
    output = ScrolledText(pane, width=85, height=10)
    output.grid(row=7, column=0, columnspan=5, sticky="nsew")
    pane.rowconfigure(6, weight=2)
    pane.rowconfigure(7, weight=1)
    for col in range(5):
        pane.columnconfigure(col, weight=1)
    status = tk.StringVar(value="Choose a workflow")
    ttk.Label(pane, textvariable=status).grid(row=5, column=0, columnspan=5, sticky="w")
    pool = ThreadPoolExecutor(max_workers=1)
    buttons = []

    def start(target):
        try:
            settings = Settings(contract=fields["contract"].get().strip(),
                                as_of=date.fromisoformat(fields["as_of"].get()).isoformat(),
                                **{k: int(fields[k].get()) for k in ("draws", "days", "seed")})
            if min(settings.draws, settings.days) < 1 or not 0 <= settings.seed < 2**32:
                raise ValueError("Use positive draws and sessions, and a 32-bit unsigned seed.")
        except ValueError as exc:
            status.set(str(exc))
            return
        for button in buttons:
            button.state(["disabled"])
        status.set("Running " + target)
        output.delete("1.0", "end")
        for name in execution_order(target, NODES):
            output.insert("end", " + ".join(NODES[name].inputs or ("Inputs",)) + " → " + name + "\n")
        future = pool.submit(run_workflow, target, settings)

        def finish():
            if not future.done():
                root.after(100, finish)
                return
            try:
                result, seconds = future.result()
                if target in ("forecast_chart", "bell_report"):
                    plot = "bell_chart" if target == "bell_report" else target
                    path = result["chart"] if target == "bell_report" else result
                    show_chart(plot, path)
                output.insert("end", "\n" + json.dumps(result, indent=2))
                status.set("   ".join(f"{n} {t*1000:.1f} ms" for n, t in seconds.items()))
            except Exception as exc:
                status.set("Workflow failed")
                output.insert("end", str(exc))
            for button in buttons:
                button.state(["!disabled"])
        root.after(100, finish)

    def show_chart(target, path):
        svg = ElementTree.parse(path).getroot()
        chart_data[target] = svg
        redraw(target)
        return [item.text for item in svg.findall("{*}text")]

    def load_at_launch():
        for button in buttons:
            button.state(["disabled"])
        status.set("Calculating charts…")
        pending = [(label, target, pool.submit(run_workflow, target, defaults))
                   for label, target in startup]
        failures = []

        def collect():
            for item in pending.copy():
                label, target, future = item
                if not future.done():
                    continue
                pending.remove(item)
                try:
                    path, _ = future.result()
                    labels = show_chart(target, path)
                    summary = [line for line in labels if line.startswith(("Next (", "Mean ", "Historical linear trend"))]
                    output.insert("end", label + "\n" + "\n".join(summary) + "\n\n")
                except Exception as exc:
                    failures.append(label)
                    plots[target].delete("all")
                    plots[target].create_text(12, 16, anchor="w", text=label + " unavailable")
                    output.insert("end", f"{label}: {exc}\n")
            if pending:
                root.after(100, collect)
            else:
                status.set("Unavailable: " + ", ".join(failures) if failures else "Charts ready")
                for button in buttons:
                    button.state(["!disabled"])
        collect()

    for i, (label, target) in enumerate(WORKFLOWS.items()):
        button = ttk.Button(pane, text=label, command=lambda t=target: start(t))
        button.grid(row=2+i//3, column=i%3, sticky="ew")
        buttons.append(button)
    root.after_idle(load_at_launch)
    try:
        root.mainloop()
    finally:
        pool.shutdown(wait=False)


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument("--browser", action="store_true", help="Open the calculated charts in your browser")
    if parser.parse_args().browser:
        browser_view()
    else:
        main()
