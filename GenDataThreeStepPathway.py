import matplotlib.pyplot as plt
import numpy as np
import tellurium as te

# 1. Load the model
r = te.loada(
    "model s() v1: A->B; k1*A; v2: B->C; (k2*B)/(Km+B); A=10; k1=0.3; Km=0.8; k2=1.5; end"
)

# 2. Simulate the clean system (high resolution)
sim_clean = r.simulate(0, 10, 100)  # Advances model state to t=10

# !!! FIX: Reset the internal model state back to t=0 and initial concentrations !!!
r.reset()

# 3. Simulate sparse points for noisy data collection
sim_noisy = r.simulate(0, 10, 15)  # Now starts correctly from t=0

# 4. Apply additive Gaussian noise to the sparse data points (columns 1, 2, 3).
#
#    Additive (not multiplicative lognormal as before) so that the standard
#    deviation we draw the noise from is a single absolute number per point,
#    which is exactly what we write back into the CSV as the "± error" term.
#    That makes the error bars the app draws, and its error-weighted fit,
#    reflect the true generating noise rather than an approximation of it.
np.random.seed(42)

base_sigma = 0.15  # constant absolute std dev (concentration units); 0.0 = no noise

# Set True to vary the noise from point to point (each point/species gets its
# own sigma, base_sigma scaled by a random factor in [0.5, 1.5]) — useful for
# exercising the per-point weighting. Set False for a genuinely constant sigma.
VARY_NOISE = True

n_points, n_species = sim_noisy[:, 1:4].shape
if VARY_NOISE:
    sigma_matrix = base_sigma * np.random.uniform(0.5, 4.5, size=(n_points, n_species))
else:
    sigma_matrix = np.full((n_points, n_species), base_sigma)

sim_noisy[:, 1:4] += np.random.normal(loc=0.0, scale=sigma_matrix)

# 5. Save noisy matrix to CSV, writing each species cell as "value +/- error".
#    The time column (0) carries no error term. The app's CSV reader recognises
#    the ASCII "+/-" marker and stores the error per point (used by "from data
#    errors" weighting and to draw the error bars). Plain "+/-" (rather than the
#    U+00B1 sign) keeps the file typeable by hand in any editor.
colnames = sim_noisy.colnames
lines = [",".join(colnames)]
for row_i in range(sim_noisy.shape[0]):
    cells = [f"{sim_noisy[row_i, 0]:.6g}"]  # time: plain number, no error
    for col_i in range(1, 4):
        value = sim_noisy[row_i, col_i]
        error = sigma_matrix[row_i, col_i - 1]
        cells.append(f"{value:.6g} +/- {error:.6g}")
    lines.append(",".join(cells))

with open("ThreeStep_noisy_data.csv", "w") as f:
    f.write("\n".join(lines) + "\n")

# 6. Plotting Code
plt.figure(figsize=(8, 5))
colors = ["#1f77b4", "#ff7f0e", "#2ca02c"]

for i, species in enumerate(["A", "B", "C"], start=1):
    plt.plot(
        sim_clean[:, 0],
        sim_clean[:, i],
        label=f"Clean {species}",
        color=colors[i - 1],
        linewidth=2,
    )
    plt.errorbar(
        sim_noisy[:, 0],
        sim_noisy[:, i],
        yerr=sigma_matrix[:, i - 1],
        fmt="o",
        label=f"Noisy {species} (Data)",
        color=colors[i - 1],
        markeredgecolor="k",
        ecolor=colors[i - 1],
        capsize=3,
        zorder=3,
    )

plt.title("Synthetic Parameter Fitting Benchmark (State Reset Fixed)")
plt.xlabel("Time (Arbitrary Units)")
plt.ylabel("Concentration")
plt.grid(True, linestyle="--", alpha=0.5)
plt.legend()
plt.tight_layout()
plt.show()
