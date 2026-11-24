'use strict';

const translationSlot = '__RW_PASS_TRANSLATION_SLOT__';

for (const item of document.querySelectorAll('[data-i18n]')) {
    const [ attr, key ] = trAttribute(item.getAttribute('data-i18n'));
    if (!key) {
        continue;
    }

    const slot = item.querySelector(':scope > [data-i18n-slot]');
    const placeholder = slot ? translationSlot : item.getAttribute('data-i18n-placeholder');
    const translation = getTranslation(key, placeholder);
    if (attr) {
        item.setAttribute(attr, translation);
    } else if (item.hasAttribute('href')) {
        item.textContent = translation;
    } else {
        item.replaceChildren(translationContent(translation, slot));
    }

    item.removeAttribute('data-i18n');
}

// Keep translated text inert. Only the small set of formatting used by the
// bundled locales and DOM nodes already declared in the page are inserted.
function translationContent(translation, slot) {
    const content = document.createDocumentFragment();
    const tokens = /<(em|code)>([^<]*)<\/\1>|<br\s*\/?>|__RW_PASS_TRANSLATION_SLOT__/g;
    let end = 0;
    for (const match of translation.matchAll(tokens)) {
        content.append(translation.slice(end, match.index));
        if (match[0] === translationSlot && slot) {
            content.append(slot);
        } else if (match[1]) {
            const element = document.createElement(match[1]);
            element.textContent = match[2];
            content.append(element);
        } else if (match[0].startsWith('<br')) {
            content.append(document.createElement('br'));
        } else {
            content.append(match[0]);
        }
        end = match.index + match[0].length;
    }
    content.append(translation.slice(end));
    return content;
}

function trAttribute(key) {
    const attribute = /^\[(\w+)\]/.exec(key);
    return attribute ? [ attribute[1], key.slice(attribute[0].length) ] : [ '', key ];
}

function getTranslation(key, placeholder) {
    const translation = placeholder ? browser.i18n.getMessage(key, placeholder) : browser.i18n.getMessage(key);
    if (placeholder && !translation.includes(placeholder)) {
        return translation ? `${translation} ${placeholder}` : placeholder;
    }
    return translation;
}
