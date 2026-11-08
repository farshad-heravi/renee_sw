"""Global 2D scan-to-map matching on an occupancy grid (pure numpy/scipy, no ROS).

Used by relocalize_service (/relocalize_global) to find the robot pose from a laser scan with no
initial guess: a likelihood-field search over every free cell and yaw (FFT correlation), then ICP.

OccupancyGrid layout (nav_msgs/OccupancyGrid): `data` is row-major, `width` columns x `height`
rows. Cell (row, col) covers x in [ox + col*res, ox + (col+1)*res) and y in
[oy + row*res, oy + (row+1)*res), where (ox, oy) is `info.origin.position`. Row 0 is therefore at
the origin y (the lowest y) and x grows to the right. Cell centre: (ox + (col+.5)*res, oy + (row+.5)*res).
Arrays here are indexed [row, col]. Origin yaw is assumed 0.

Author: Alexis Fraudita (alexis.fraudita@iit.it)
"""
from typing import Sequence, Tuple

import numpy as np
from scipy.ndimage import distance_transform_edt
from scipy.signal import fftconvolve
from scipy.spatial import cKDTree

OCCUPIED_MIN = 65  # OccupancyGrid value >= this is occupied
FREE_MAX = 20      # 0 <= value < this is free (-1 is unknown)


def occupancy_from_grid(data: Sequence[int], width: int, height: int) -> Tuple[np.ndarray, np.ndarray]:
    """Return (occupied, free) boolean arrays of shape (height, width) from OccupancyGrid data."""
    grid = np.asarray(data, dtype=np.int16).reshape(height, width)
    return grid >= OCCUPIED_MIN, (grid >= 0) & (grid < FREE_MAX)


def likelihood_field(occupied: np.ndarray, resolution: float, sigma_m: float) -> np.ndarray:
    """exp(-d^2 / 2 sigma^2), d = distance [m] from each cell to the nearest occupied cell."""
    dist = distance_transform_edt(~occupied) * resolution
    return np.exp(-0.5 * (dist / sigma_m) ** 2)


def cell_centers(mask: np.ndarray, origin_xy: Tuple[float, float], resolution: float) -> np.ndarray:
    """World (x, y) [m] of the centres of the True cells of mask, shape (N, 2)."""
    rows, cols = np.nonzero(mask)
    return np.column_stack((origin_xy[0] + (cols + 0.5) * resolution,
                            origin_xy[1] + (rows + 0.5) * resolution))


def _rotate(points: np.ndarray, yaw: float) -> np.ndarray:
    c, s = np.cos(yaw), np.sin(yaw)
    return points @ np.array([[c, s], [-s, c]])  # == (R @ p.T).T


def global_match(points_base: np.ndarray, field: np.ndarray, free_mask: np.ndarray,
                 origin_xy: Tuple[float, float], resolution: float,
                 yaw_step_deg: float) -> Tuple[float, float, float, float]:
    """Best (x, y, yaw [rad], score) of the base in the map for scan points given in the base frame.

    For each yaw the rotated points are splatted into a kernel image (cell = map resolution,
    base at the centre cell) and cross-correlated with the likelihood field, which gives for every
    base cell the sum of field values under the points. Cross-correlation is computed as
    fftconvolve(field, kernel[::-1, ::-1], 'same'); with an odd kernel this keeps out[row, col]
    aligned with field[row, col], i.e. the base sitting at cell (row, col). Cells not in free_mask
    are ignored. score = mean field value of the points (1 = every point on an occupied cell).
    The result is quantised to the map resolution; refine it with refine_icp.
    """
    n = len(points_base)
    if n == 0:
        raise ValueError('no scan points')
    reach = int(np.ceil(np.max(np.linalg.norm(points_base, axis=1)) / resolution)) + 2
    size = 2 * reach + 1
    best = (-1.0, 0, 0, 0.0)  # score, row, col, yaw
    for yaw in np.deg2rad(np.arange(0.0, 360.0, yaw_step_deg)):
        # Point offset from the base cell centre, in cells (row axis is +y, col axis is +x),
        # splatted bilinearly onto the 4 nearest kernel cells to avoid quantisation error.
        off = _rotate(points_base, yaw) / resolution + reach
        c0, r0 = np.floor(off[:, 0]).astype(int), np.floor(off[:, 1]).astype(int)
        fc, fr = off[:, 0] - c0, off[:, 1] - r0
        kernel = np.zeros((size, size))
        for dr, dc, w in ((0, 0, (1 - fr) * (1 - fc)), (0, 1, (1 - fr) * fc),
                          (1, 0, fr * (1 - fc)), (1, 1, fr * fc)):
            np.add.at(kernel, (r0 + dr, c0 + dc), w)
        score = fftconvolve(field, kernel[::-1, ::-1], mode='same') / n
        score[~free_mask] = -1.0
        flat = int(np.argmax(score))
        row, col = divmod(flat, score.shape[1])
        if score[row, col] > best[0]:
            best = (float(score[row, col]), row, col, float(yaw))
    score, row, col, yaw = best
    if score < 0.0:
        raise ValueError('no free cell in the map')
    return (origin_xy[0] + (col + 0.5) * resolution,
            origin_xy[1] + (row + 0.5) * resolution, yaw, score)


def refine_icp(points_base: np.ndarray, occupied_points_map: np.ndarray, x: float, y: float,
               yaw: float, iterations: int, max_pair_m: float) -> Tuple[float, float, float, float, float]:
    """Point-to-point 2D ICP of the scan against occupied map points.

    Returns (x, y, yaw [rad], rms_m, inlier_ratio); rms is over pairs closer than max_pair_m and
    inlier_ratio is the share of scan points having such a pair, both at the final pose.
    """
    tree = cKDTree(occupied_points_map)
    for _ in range(iterations):
        pts = _rotate(points_base, yaw) + (x, y)
        dist, nn = tree.query(pts)
        ok = dist <= max_pair_m
        if ok.sum() < 3:
            break
        src, dst = pts[ok], occupied_points_map[nn[ok]]
        sc, dc = src.mean(axis=0), dst.mean(axis=0)
        u, _, vt = np.linalg.svd((src - sc).T @ (dst - dc))
        rot = vt.T @ np.diag([1.0, np.linalg.det(vt.T @ u.T)]) @ u.T
        t = dc - rot @ sc
        x, y = (rot @ np.array([x, y]) + t).tolist()
        yaw += float(np.arctan2(rot[1, 0], rot[0, 0]))
    dist, _ = tree.query(_rotate(points_base, yaw) + (x, y))
    ok = dist <= max_pair_m
    rms = float(np.sqrt(np.mean(dist[ok] ** 2))) if ok.any() else float('inf')
    yaw = float(np.arctan2(np.sin(yaw), np.cos(yaw)))
    return x, y, yaw, rms, float(ok.mean())


def region_support(points_map: np.ndarray, occupied_points_map: np.ndarray,
                   center_xy: Tuple[float, float], radius_m: float,
                   tol_m: float) -> Tuple[int, float]:
    """Of the scan points within radius_m of center_xy, (count, share within tol_m of an occupied cell)."""
    near = points_map[np.linalg.norm(points_map - np.asarray(center_xy), axis=1) <= radius_m]
    if len(near) == 0:
        return 0, 0.0
    dist, _ = cKDTree(occupied_points_map).query(near)
    return len(near), float(np.mean(dist <= tol_m))
