import { describe, it, expect } from 'vitest';
import {
  validateThemeName,
  validatePath,
  validateSnapshotTimestamp,
  validateHotkeyBinding,
  assertValidThemeName,
  assertValidPath,
  assertValidSnapshotTimestamp,
  assertValidHotkeyBindings,
  assertValidServiceName,
  assertValidWindhawkModId,
  assertValidProfileTier,
  assertValidEarTrumpetTheme,
} from './validation';

describe('Client-Side Validation Utilities', () => {
  describe('validateThemeName', () => {
    it('accepts valid alphanumeric, hyphenated, and underscored names', () => {
      expect(validateThemeName('nord').valid).toBe(true);
      expect(validateThemeName('catppuccin-mocha').valid).toBe(true);
      expect(validateThemeName('tokyo_night_123').valid).toBe(true);
    });

    it('accepts names with spaces, including shipped themes (BUG-02)', () => {
      expect(validateThemeName('Tokyo Night Dark').valid).toBe(true);
      expect(validateThemeName('Tokyo Night Light').valid).toBe(true);
      expect(validateThemeName('Catppuccin Mocha').valid).toBe(true);
      expect(validateThemeName('custom theme 1').valid).toBe(true);
    });

    it('rejects empty, null, or whitespace-only names', () => {
      expect(validateThemeName('').valid).toBe(false);
      expect(validateThemeName('   ').valid).toBe(false);
    });

    it('rejects names with path traversal tokens or slashes', () => {
      expect(validateThemeName('../evil').valid).toBe(false);
      expect(validateThemeName('foo/bar').valid).toBe(false);
      expect(validateThemeName('foo\\bar').valid).toBe(false);
    });

    it('rejects names with special punctuation or shell meta-characters', () => {
      expect(validateThemeName('theme;rm -rf').valid).toBe(false);
      expect(validateThemeName('theme$env').valid).toBe(false);
      expect(validateThemeName('theme<script>').valid).toBe(false);
      expect(validateThemeName('theme|pipe').valid).toBe(false);
    });

    it('accepts names with internal dots (e.g. dark_theme.v1)', () => {
      expect(validateThemeName('dark_theme.v1').valid).toBe(true);
      expect(validateThemeName('nord.2026').valid).toBe(true);
    });

    it('rejects names starting with - or ., ending with ., or exceeding 64 chars', () => {
      expect(validateThemeName('-leading-dash').valid).toBe(false);
      expect(validateThemeName('.leading-dot').valid).toBe(false);
      expect(validateThemeName('trailing-dot.').valid).toBe(false);
      expect(validateThemeName('a'.repeat(64)).valid).toBe(true);
      expect(validateThemeName('a'.repeat(65)).valid).toBe(false);
    });

    it('assertValidThemeName accepts valid theme names with spaces', () => {
      expect(() => assertValidThemeName('Tokyo Night Dark')).not.toThrow();
    });

    it('assertValidThemeName throws AppError on failure', () => {
      expect(() => assertValidThemeName('../../hack')).toThrowError();
    });
  });

  describe('validatePath', () => {
    it('accepts valid absolute and relative Windows paths', () => {
      expect(validatePath('C:\\Users\\user\\Pictures\\wall.png').valid).toBe(true);
      expect(validatePath('wallpapers/dark.jpg').valid).toBe(true);
      expect(validatePath('D:\\assets\\bg.jpeg').valid).toBe(true);
    });

    it('rejects empty or whitespace-only paths', () => {
      expect(validatePath('').valid).toBe(false);
      expect(validatePath('   ').valid).toBe(false);
    });

    it('rejects path traversal attempts (..)', () => {
      expect(validatePath('../../Windows/System32').valid).toBe(false);
      expect(validatePath('C:\\photos\\..\\..\\secret.txt').valid).toBe(false);
    });

    it('rejects illegal Windows filename characters (< > " | ? *)', () => {
      expect(validatePath('C:\\test<bad>.png').valid).toBe(false);
      expect(validatePath('C:\\test|bad.png').valid).toBe(false);
      expect(validatePath('C:\\test?bad.png').valid).toBe(false);
      expect(validatePath('C:\\test*bad.png').valid).toBe(false);
    });

    it('rejects control characters including DEL (\\x7f) and null bytes', () => {
      expect(validatePath('C:\\wall\x7f.png').valid).toBe(false);
      expect(validatePath('C:\\wall\0.png').valid).toBe(false);
    });

    it('assertValidPath throws AppError on failure', () => {
      expect(() => assertValidPath('../traversal')).toThrowError();
    });
  });

  describe('validateSnapshotTimestamp', () => {
    it('accepts valid alphanumeric, underscore, and hyphen timestamps', () => {
      expect(validateSnapshotTimestamp('20261122_120000').valid).toBe(true);
      expect(validateSnapshotTimestamp('backup-2026-11-22').valid).toBe(true);
      expect(validateSnapshotTimestamp('snap_01').valid).toBe(true);
    });

    it('rejects empty, null, or whitespace-only timestamps', () => {
      expect(validateSnapshotTimestamp('').valid).toBe(false);
      expect(validateSnapshotTimestamp('   ').valid).toBe(false);
    });

    it('rejects timestamps with spaces or special characters', () => {
      expect(validateSnapshotTimestamp('2026 11 22').valid).toBe(false);
      expect(validateSnapshotTimestamp('backup@123').valid).toBe(false);
      expect(validateSnapshotTimestamp('snap$').valid).toBe(false);
    });

    it('rejects path traversal tokens, slashes, or null bytes', () => {
      expect(validateSnapshotTimestamp('../snap').valid).toBe(false);
      expect(validateSnapshotTimestamp('dir/snap').valid).toBe(false);
      expect(validateSnapshotTimestamp('dir\\snap').valid).toBe(false);
      expect(validateSnapshotTimestamp('snap\0evil').valid).toBe(false);
    });

    it('assertValidSnapshotTimestamp accepts valid timestamps', () => {
      expect(() => assertValidSnapshotTimestamp('20261122_090000')).not.toThrow();
    });

    it('assertValidSnapshotTimestamp throws AppError on invalid timestamps', () => {
      expect(() => assertValidSnapshotTimestamp('../../bad')).toThrowError();
      expect(() => assertValidSnapshotTimestamp('invalid spaces')).toThrowError();
    });
  });

  describe('validateHotkeyBinding & assertValidHotkeyBindings', () => {
    it('accepts clean hotkey bindings', () => {
      expect(
        validateHotkeyBinding({ key: 'q', command: 'komorebic close', rawComment: 'Close window', modifiers: ['alt'] })
          .valid
      ).toBe(true);
      expect(() =>
        assertValidHotkeyBindings([{ key: 'q', command: 'komorebic close', rawComment: 'Close', modifiers: ['alt'] }])
      ).not.toThrow();
    });

    it('rejects line-breaks and null bytes in key, command, rawComment, or modifiers', () => {
      expect(validateHotkeyBinding({ key: 'q\nalt+x', command: 'close' }).valid).toBe(false);
      expect(validateHotkeyBinding({ key: 'q', command: 'close\r\nwin+r : calc' }).valid).toBe(false);
      expect(validateHotkeyBinding({ key: 'q', command: 'close', rawComment: 'bad\ncomment' }).valid).toBe(false);
      expect(validateHotkeyBinding({ key: 'q', command: 'close', modifiers: ['alt\0'] }).valid).toBe(false);
      expect(() => assertValidHotkeyBindings([{ key: 'q', command: 'close\ninject' }])).toThrowError();
    });
  });

  describe('Allowlist assertions', () => {
    it('validates service names', () => {
      expect(() => assertValidServiceName('komorebi')).not.toThrow();
      expect(() => assertValidServiceName('all')).not.toThrow();
      expect(() => assertValidServiceName('evil-svc')).toThrowError();
    });

    it('validates Windhawk mod IDs', () => {
      expect(() => assertValidWindhawkModId('taskbar-autohide')).not.toThrow();
      expect(() => assertValidWindhawkModId('unknown-mod')).toThrowError();
    });

    it('validates performance profile tiers', () => {
      expect(() => assertValidProfileTier('balanced')).not.toThrow();
      expect(() => assertValidProfileTier('visual-rich')).not.toThrow();
      expect(() => assertValidProfileTier('gaming')).not.toThrow();
      expect(() => assertValidProfileTier('../evil')).toThrowError();
    });

    it('validates EarTrumpet themes', () => {
      expect(() => assertValidEarTrumpetTheme('Dark')).not.toThrow();
      expect(() => assertValidEarTrumpetTheme('Neon')).toThrowError();
    });
  });
});
