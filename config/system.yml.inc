  - module: system
    datasets: [host, login, package, user]
    period: 1m
    state.period: 12h
    user.detect_password_changes: true
