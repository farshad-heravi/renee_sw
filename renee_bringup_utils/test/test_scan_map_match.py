"""Tests for scan_map_match: synthetic room, simulated scan, global match + ICP.

Author: Alexis Fraudita (alexis.fraudita@iit.it)
"""
import numpy as np

from renee_bringup_utils.scan_map_match import (
    cell_centers, global_match, likelihood_field, occupancy_from_grid, refine_icp, region_support)

RES = 0.1
ORIGIN = (-3.0, 2.0)  # non-zero origin on purpose


def make_room():
    """8 x 6 m room with an asymmetric L-shaped block and a small pillar. Returns (occ, free)."""
    occ = np.zeros((60, 80), dtype=bool)
    occ[0, :] = occ[-1, :] = occ[:, 0] = occ[:, -1] = True
    occ[20:25, 10:40] = True   # wall piece
    occ[20:45, 35:40] = True   # makes an L
    occ[45:48, 60:63] = True   # pillar
    occ[1:15, 1:20] = True     # corner block (breaks the 180 deg symmetry of the room)
    return occ, ~occ


def simulate_scan(occ, pose, max_range=8.0, n_rays=360):
    """Ray-cast from pose=(x, y, yaw); returns hit points in the base frame."""
    x, y, yaw = pose
    pts = []
    for a in np.linspace(-np.pi, np.pi, n_rays, endpoint=False):
        for r in np.arange(0.05, max_range, 0.05):
            wx, wy = x + r * np.cos(yaw + a), y + r * np.sin(yaw + a)
            col, row = int((wx - ORIGIN[0]) // RES), int((wy - ORIGIN[1]) // RES)
            if not (0 <= row < occ.shape[0] and 0 <= col < occ.shape[1]):
                break
            if occ[row, col]:
                pts.append((r * np.cos(a), r * np.sin(a)))
                break
    return np.array(pts)


def test_global_match_and_icp_recover_pose():
    occ, free = make_room()
    true = (1.7, 4.3, np.deg2rad(130.0))
    pts = simulate_scan(occ, true) + np.random.default_rng(0).normal(0, 0.01, (1, 2))
    field = likelihood_field(occ, RES, 0.1)
    x, y, yaw, score = global_match(pts, field, free, ORIGIN, RES, 2.0)
    mp = cell_centers(occ, ORIGIN, RES)
    x, y, yaw, rms, inl = refine_icp(pts, mp, x, y, yaw, 30, 0.3)
    assert np.hypot(x - true[0], y - true[1]) < 0.1
    d = np.arctan2(np.sin(yaw - true[2]), np.cos(yaw - true[2]))
    assert abs(np.degrees(d)) < 3.0
    assert inl > 0.9 and score > 0.5


def test_region_support():
    occ, _ = make_room()
    mp = cell_centers(occ, ORIGIN, RES)
    on = mp[:5] + 0.02
    off = np.array([[0.0, 5.0]])  # open floor, far from walls
    n, ratio = region_support(np.vstack((on, off)), mp, (0.0, 5.0), 100.0, 0.1)
    assert n == 6 and abs(ratio - 5 / 6) < 1e-9
    assert region_support(on, mp, (100.0, 100.0), 1.0, 0.1) == (0, 0.0)


def test_occupancy_from_grid_thresholds():
    occ, free = occupancy_from_grid([-1, 0, 19, 20, 64, 65, 100, 50], 4, 2)
    assert occ.tolist() == [[False, False, False, False], [False, True, True, False]]
    assert free.tolist() == [[False, True, True, False], [False, False, False, False]]


def test_index_to_world_mapping_with_origin():
    occ = np.zeros((4, 5), dtype=bool)
    occ[1, 3] = True  # row 1 -> y in [2.1, 2.2), col 3 -> x in [-2.7, -2.6)
    c = cell_centers(occ, ORIGIN, RES)
    assert np.allclose(c, [[-2.65, 2.15]])
    free = np.ones_like(occ)
    field = likelihood_field(occ, RES, 0.1)
    # One point 0.1 m in +x of the base: best base cell is the one just left of the occupied cell.
    x, y, _, _ = global_match(np.array([[0.1, 0.0]]), field, free, ORIGIN, RES, 90.0)
    assert np.isclose(x, -2.75) and np.isclose(y, 2.15)
