(function () {
  'use strict';
  function byId(id) { return document.getElementById(id); }

  var storageKey = 'mocha-dashboard-tasks-v1';
  var tasks = [];
  try {
    var saved = JSON.parse(localStorage.getItem(storageKey) || '[]');
    tasks = Array.isArray(saved) ? saved.filter(function (task) {
      return task && typeof task.title === 'string';
    }) : [];
  } catch (error) {
    byId('storage-warning').hidden = false;
  }

  function drawTasks() {
    var list = byId('tasks');
    list.textContent = '';
    var open = tasks.filter(function (task) { return !task.done; }).length;
    byId('task-summary').textContent = tasks.length
      ? open + ' 项未完成 · ' + (tasks.length - open) + ' 项已完成'
      : '暂无待办';
    tasks.forEach(function (task, index) {
      var row = document.createElement('li');
      var label = document.createElement('label');
      var checkbox = document.createElement('input');
      var title = document.createElement('span');
      var remove = document.createElement('button');
      checkbox.type = 'checkbox';
      checkbox.checked = !!task.done;
      checkbox.onchange = function () {
        task.done = checkbox.checked;
        commit();
      };
      title.textContent = task.title;
      label.className = task.done ? 'done' : '';
      label.appendChild(checkbox);
      label.appendChild(title);
      remove.type = 'button';
      remove.textContent = '删除';
      remove.setAttribute('aria-label', '删除待办 ' + task.title);
      remove.onclick = function () { tasks.splice(index, 1); commit(); };
      row.appendChild(label);
      row.appendChild(remove);
      list.appendChild(row);
    });
  }

  function commit() {
    try {
      localStorage.setItem(storageKey, JSON.stringify(tasks));
      byId('storage-warning').hidden = true;
    } catch (error) {
      byId('storage-warning').hidden = false;
    }
    drawTasks();
  }

  function addTask(title) {
    title = title.trim().slice(0, 120);
    if (!title) return false;
    tasks.push({ title: title, done: false });
    commit();
    return true;
  }

  function clockText(date) {
    function pad(value) { return value < 10 ? '0' + value : String(value); }
    return pad(date.getHours()) + ':' + pad(date.getMinutes());
  }

  function updateClock() {
    var now = new Date();
    var time = clockText(now);
    byId('clock').textContent = time;
    byId('clock').dateTime = time;
    byId('date').textContent = now.toLocaleDateString('zh-CN', {
      month: 'long', day: 'numeric', weekday: 'long'
    });
  }

  function handleCommand(command) {
    command = command.trim();
    var match = /^(?:添加待办|记个待办)[\s：:]+(.+)$/.exec(command);
    var reply;
    if (match && addTask(match[1])) {
      reply = '已添加：' + tasks[tasks.length - 1].title;
    } else if (/^(查看待办|还有什么没做)[？?]?$/.test(command)) {
      var open = tasks.filter(function (task) { return !task.done; });
      reply = open.length ? open.map(function (task, index) {
        return (index + 1) + '. ' + task.title;
      }).join('\n') : '暂无未完成的待办。';
    } else if (/^(现在几点|几点了)[？?]?$/.test(command)) {
      reply = '现在是 ' + clockText(new Date()) + '。';
    } else {
      reply = '可以输入「添加待办 喝水」「查看待办」或「现在几点」。';
    }
    byId('reply').textContent = reply;
  }

  byId('task-form').onsubmit = function (event) {
    event.preventDefault();
    if (addTask(byId('task-input').value)) byId('task-input').value = '';
  };
  byId('assistant-form').onsubmit = function (event) {
    event.preventDefault();
    handleCommand(byId('command').value);
    byId('command').value = '';
  };
  Array.prototype.forEach.call(document.querySelectorAll('[data-command]'), function (button) {
    button.onclick = function () { handleCommand(button.getAttribute('data-command')); };
  });

  var panels = document.querySelectorAll('[data-panel]');
  var navigation = document.querySelectorAll('[data-view]');
  var homePanels = ['ai', 'life', 'dev', 'media'];

  function showView(view) {
    byId('workspace').className = view === 'home' ? 'workspace' : 'workspace single';
    Array.prototype.forEach.call(panels, function (panel) {
      var name = panel.getAttribute('data-panel');
      panel.hidden = view === 'home' ? homePanels.indexOf(name) === -1 : name !== view;
    });
    Array.prototype.forEach.call(navigation, function (button) {
      if (button.getAttribute('data-view') === view) button.setAttribute('aria-current', 'page');
      else button.removeAttribute('aria-current');
    });
    window.scrollTo(0, 0);
  }
  Array.prototype.forEach.call(navigation, function (button) {
    button.onclick = function () { showView(button.getAttribute('data-view')); };
  });
  showView('home');

  function updateNetwork() {
    byId('network').textContent = navigator.onLine ? '网络可用' : '离线';
  }
  window.addEventListener('online', updateNetwork);
  window.addEventListener('offline', updateNetwork);
  updateNetwork();

  if (navigator.getBattery) navigator.getBattery().then(function (battery) {
    function updateBattery() {
      byId('battery').textContent = Math.round(battery.level * 100) + '%';
      byId('battery').hidden = false;
    }
    battery.addEventListener('levelchange', updateBattery);
    updateBattery();
  }).catch(function () {});

  var night = byId('night');
  try { night.checked = localStorage.getItem('mocha-dashboard-night') === '1'; } catch (error) {}
  function setTheme() { document.documentElement.className = night.checked ? 'night' : ''; }
  night.onchange = function () {
    setTheme();
    try { localStorage.setItem('mocha-dashboard-night', night.checked ? '1' : '0'); } catch (error) {}
  };
  setTheme();

  updateClock();
  setInterval(updateClock, 5000);
  drawTasks();
}());
