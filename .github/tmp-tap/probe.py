import re
p='ios/Tern/Motion.swift'; s=open(p).read()
s=s.replace('reduced ? nil : .smooth(duration: 0.34)','reduced ? nil : .linear(duration: UserDefaults.standard.bool(forKey: "slowGrow") ? 8 : 0.34)'); assert 'slowGrow' in s; open(p,'w').write(s)
p='ios/Tern/Header.swift'; s=open(p).read()
def r(a,b):
    global s
    assert s.count(a)==1,a; s=s.replace(a,b)
r('''            swipe.delegate = self
''','''            swipe.delegate = self
            swipe.addTarget(self, action: #selector(probe(_:)))
            NSLog("EDGE appeared %d delegate %@", navigationController?.viewControllers.count ?? 0, String(describing: Unmanaged.passUnretained(self).toOpaque()))
''')
r('''        func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
            guard let stack = navigationController else { return false }
            return stack.viewControllers.count > 1 && stack.transitionCoordinator == nil
        }
''','''        @objc func probe(_ swipe: UIGestureRecognizer) {
            guard swipe.state != .changed else { return }
            NSLog("EDGE pop state %d count %d coordinator %@", swipe.state.rawValue, navigationController?.viewControllers.count ?? 0, String(describing: navigationController?.transitionCoordinator))
        }
        func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
            guard let stack = navigationController else { return false }
            NSLog("EDGE begin? count %d coordinator %@ variant %d", stack.viewControllers.count, String(describing: stack.transitionCoordinator), UserDefaults.standard.integer(forKey: "edgeVariant"))
            if UserDefaults.standard.integer(forKey: "edgeVariant") == 1 { return stack.viewControllers.count > 1 }
            return stack.viewControllers.count > 1 && stack.transitionCoordinator == nil
        }
''')
r('''            other is UIPanGestureRecognizer && !(other.view is UIWindow)
''','''            UserDefaults.standard.integer(forKey: "edgeVariant") != 2 && other is UIPanGestureRecognizer && !(other.view is UIWindow)
''')
r('''            (navigationController?.viewControllers.count ?? 0) > 1
''','''            { NSLog("EDGE pop touch count %d", navigationController?.viewControllers.count ?? 0); return (navigationController?.viewControllers.count ?? 0) > 1 }()
''')
open(p,'w').write(s)
p='ios/Tern/AnswerSwipe.swift'; s=open(p).read()
r('other is UIPanGestureRecognizer, !(other is UIScreenEdgePanGestureRecognizer) else','other is UIPanGestureRecognizer, UserDefaults.standard.integer(forKey: "edgeVariant") == 3 || !(other is UIScreenEdgePanGestureRecognizer) else')
open(p,'w').write(s)
