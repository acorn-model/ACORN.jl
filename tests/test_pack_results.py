"""Tests for packing PowerSimulations' tables into results.nc: batch/pack_results.py."""
import importlib.util
import sys
from pathlib import Path

import numpy as np
import pandas as pd
import pytest
import xarray as xr

ROOT = Path(__file__).resolve().parents[1]


def load(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[path.stem] = mod
    spec.loader.exec_module(mod)
    return mod


pack_results = load(ROOT / "batch" / "pack_results.py")

TIMES = pd.date_range("2019-01-01", periods=3, freq="h")
TABLES = {
    "ActivePowerVariable__ThermalStandard": pd.DataFrame(
        {"DateTime": np.repeat(TIMES, 2), "name": ["gas_a", "gas_b"] * 3, "value": [1.0, 2.0, 3.0, 4.0, 5.0, 6.5]}),
    "ActivePowerReserveVariable__VariableReserve__Spin": pd.DataFrame(
        {"DateTime": TIMES, "name": ["gas_a"] * 3, "value": [0.5, 0.25, 0.0]}),
}


def write_v1(folder):
    """A version-1 results folder: one long CSV per table, and one of ACORN's own files."""
    folder.mkdir()
    for key, df in TABLES.items():
        df.to_csv(folder / f"{key}_UC.csv", index=False)
    pd.DataFrame({"zone": ["A"], "unserved_mwh": [0.0]}).to_csv(folder / "unserved_summary.csv", index=False)
    return folder


def long_sorted(df):
    return df.assign(DateTime=pd.to_datetime(df.DateTime).astype("datetime64[ns]"), name=df.name.astype(str)) \
             .sort_values(["DateTime", "name"]).reset_index(drop=True)[["DateTime", "name", "value"]]


def packed(folder, key):
    """The table `key` of a packed results.nc in long form, without the hours that have no value."""
    with xr.open_dataset(folder / "results.nc") as ds:
        wide = ds[f"{key}_UC"].to_pandas()
    wide.index.name, wide.columns.name = "DateTime", "name"
    return wide.stack().dropna().rename("value").reset_index()


def test_packed_file_holds_the_tables(tmp_path):
    v1 = write_v1(tmp_path / "v1")
    out = tmp_path / "packed"
    stats = pack_results.pack(v1, out)
    assert stats["tables"] == 2 and (out / "results.nc").exists() and (out / "unserved_summary.csv").exists()
    for key, df in TABLES.items():
        pd.testing.assert_frame_equal(long_sorted(packed(out, key)), long_sorted(df))
    with xr.open_dataset(out / "results.nc") as ds:
        assert sorted(v for v in ds.data_vars) == sorted(f"{key}_UC" for key in TABLES)
        assert all(ds[f"{key}_UC"].attrs["source_file"] == f"{key}_UC.csv" for key in TABLES)


def test_pack_copies_or_recasts_results_nc(tmp_path):
    v1 = write_v1(tmp_path / "v1")
    v2 = tmp_path / "v2"                    # a version-2 folder: results.nc as ACORN writes it, no table CSVs
    pack_results.pack(v1, v2)
    copied = pack_results.pack(v2, tmp_path / "copied")
    assert copied["tables"] == 2 and copied["table_csv_mb"] == 0.0
    assert (tmp_path / "copied" / "results.nc").read_bytes() == (v2 / "results.nc").read_bytes()
    pack_results.pack(v2, tmp_path / "f32", float32=True)
    with xr.open_dataset(tmp_path / "f32" / "results.nc") as ds:
        a = ds["ActivePowerVariable__ThermalStandard_UC"]
        assert a.dtype == np.float32 and float(a.sel(time=TIMES[2]).values[1]) == 6.5


def test_version2_folder_with_a_table_as_csv(tmp_path):
    """ACORN writes a table with no rows as <key>_UC.csv beside results.nc; packing must accept it."""
    v1 = write_v1(tmp_path / "v1")
    v2 = tmp_path / "v2"
    pack_results.pack(v1, v2)
    pd.DataFrame(columns=["DateTime", "name", "value"]).to_csv(v2 / "ActivePowerVariable__HydroDispatch_UC.csv",
                                                                index=False)
    stats = pack_results.pack(v2, tmp_path / "out")
    assert stats["tables"] == 2 and (tmp_path / "out" / "ActivePowerVariable__HydroDispatch_UC.csv").exists()
    assert (tmp_path / "out" / "results.nc").read_bytes() == (v2 / "results.nc").read_bytes()


def test_zonal_only_folder(tmp_path, capsys):
    """With results_detail "zonal" (schema version 3) a folder has zonal.nc and no tables: packing copies the files
    and writes no results.nc."""
    v3 = tmp_path / "v3"
    v3.mkdir()
    xr.Dataset({"generation_mw": (("time", "zone"), np.ones((3, 2)))},
               coords={"time": TIMES, "zone": ["A", "B"]}).to_netcdf(v3 / "zonal.nc")
    pd.DataFrame({"unit": ["gas_a"], "type": ["gas_cc"], "generation_mwh": [3.0]}).to_csv(v3 / "unit_summary.csv",
                                                                                         index=False)
    out = tmp_path / "out"
    pack_results.main([str(v3), str(out)])
    assert "no PowerSimulations tables" in capsys.readouterr().out
    assert not (out / "results.nc").exists()
    assert (out / "zonal.nc").read_bytes() == (v3 / "zonal.nc").read_bytes()
    assert (out / "unit_summary.csv").exists()
