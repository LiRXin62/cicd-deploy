#!/usr/bin/env bash
set -euo pipefail

TASK=$1
POM=$2
MAIN=$3
PROPS=$4

APP=/opt/cicd/apps/java/$TASK
PID_FILE=/opt/cicd/logs/$TASK.pid

exec 9>/var/lock/cicd-java-build.lock
flock 9

source /etc/profile.d/cicd-env.sh
mkdir -p "$APP" /opt/cicd/logs
cd "/opt/cicd/src/github.com/LiRXin62/$POM"

export MAVEN_OPTS="-Xmx900m"
mvn -s /opt/cicd/server/settings.xml -q -DskipTests \
  -Dmaven.compiler.fork=false -Ddocker.skip=true -DskipITs \
  -pl "$MAIN" -am package

JAR_PATH="$MAIN/target/app.jar"
for file in "$MAIN/target"/*.jar; do
  case "$file" in
    *.original) ;;
    *)
      JAR_PATH="$file"
      break
      ;;
  esac
done
cp -f "$JAR_PATH" "$APP/app.jar"

case "$TASK" in
  jeecg-boot)
    EXTRA_ARGS='--spring.datasource.dynamic.datasource.master.username=xice --spring.datasource.dynamic.datasource.master.password=xice_Mysql_2026 --spring.datasource.druid.username=xice --spring.datasource.druid.password=xice_Mysql_2026'
    ;;
  ruoyi-vue-pro)
    EXTRA_ARGS='--spring.datasource.dynamic.datasource.master.username=xice --spring.datasource.dynamic.datasource.master.password=xice_Mysql_2026 --spring.datasource.dynamic.datasource.slave.username=xice --spring.datasource.dynamic.datasource.slave.password=xice_Mysql_2026 --spring.data.redis.host=127.0.0.1 --spring.data.redis.port=16379 --spring.data.redis.database=10 --spring.data.redis.password=LiRXin_Redis_0620 --spring.redis.host=127.0.0.1 --spring.redis.port=16379 --spring.redis.database=10 --spring.redis.password=LiRXin_Redis_0620 --spring.redis.redisson.address=redis://127.0.0.1:16379/10 --spring.redis.redisson.password=LiRXin_Redis_0620'
    ;;
  *)
    EXTRA_ARGS='--spring.datasource.username=xice --spring.datasource.password=xice_Mysql_2026 --spring.datasource.druid.username=xice --spring.datasource.druid.password=xice_Mysql_2026'
    ;;
esac

cat > "$APP/start.sh" <<EOS2
#!/usr/bin/env bash
set -e
cd "$APP"
exec /opt/env/jdk-21-linux/bin/java -Xms128m -Xmx384m -XX:MaxMetaspaceSize=192m -jar app.jar --spring.config.additional-location=file:/opt/cicd/server/application-server.yml,file:$PROPS $EXTRA_ARGS
EOS2
chmod +x "$APP/start.sh"

# Match the real process by cwd. Its command line only contains "app.jar",
# so the previous full-path pkill pattern never stopped running services.
find_app_pids() {
  local proc pid
  for proc in /proc/[0-9]*; do
    pid=${proc##*/}
    [[ "$pid" == "$$" ]] && continue
    [[ "$(readlink -f "$proc/cwd" 2>/dev/null || true)" == "$APP" ]] || continue
    tr '\0' '\n' < "$proc/cmdline" 2>/dev/null | grep -Fxq 'app.jar' || continue
    printf '%s\n' "$pid"
  done
}

OLD_PIDS=$(find_app_pids || true)
if [[ -n "$OLD_PIDS" ]]; then
  kill $OLD_PIDS 2>/dev/null || true
  for _ in {1..30}; do
    [[ -z "$(find_app_pids || true)" ]] && break
    sleep 0.2
  done
  REMAINING_PIDS=$(find_app_pids || true)
  [[ -z "$REMAINING_PIDS" ]] || kill -9 $REMAINING_PIDS 2>/dev/null || true
fi

# Close fd 9 in the service and everything it spawns. Keeping the build lock
# inherited would block every later Java deployment.
nohup "$APP/start.sh" > "/opt/cicd/logs/$TASK.log" 2>&1 < /dev/null 9>&- &
NEW_PID=$!
echo "$NEW_PID" > "$PID_FILE"
sleep 3
kill -0 "$NEW_PID"
echo "STARTED $TASK pid=$NEW_PID"
