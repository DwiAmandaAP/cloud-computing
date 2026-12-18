import pandas as pd

R = r"C:\lab\docker-bench\results"
pd.set_option("display.width", 200); pd.set_option("display.max_columns", 50)

df = pd.read_csv(fr"{R}\hasil.csv", sep=";", decimal=",", encoding="utf-8-sig")
df = df[df.Run > 0]                                   


m = df.drop(columns="Run").groupby("Backend").mean().T.round(2)
m["Selisih HyperV vs WSL2 (%)"] = ((m["hyperv"] - m["wsl2"]) / m["wsl2"] * 100).round(1)


print("== RATA-RATA 5 RUN ==")
print(m)

print("\n== RASIO BIND / NAMED (%) ==")
for b in ["wsl2", "hyperv"]:
    for k in ["SeqW_MiBps", "RandR_IOPS", "RandW_IOPS"]:
        print(f"{b:7s} {k:11s}: {m.loc[f'DISK_bind_{k}', b] / m.loc[f'DISK_named_{k}', b] * 100:.1f}%")

m.to_csv(fr"{R}\rata_rata.csv", sep=";", decimal=",", encoding="utf-8-sig")
print(f"\nTabel tersimpan di {R}\\rata_rata.csv")